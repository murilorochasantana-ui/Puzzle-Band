// Servico MQTT unico do app do cuidador (ver docs/mqtt.md e docs/app.md).
//
//   - conecta no broker com TLS (porta 8883), keepalive de 15 s e reconexao
//     automatica;
//   - Last Will "offline" (retain) em puzzleband/<id>/app/status e "online"
//     com horario (retain) a cada conexao e a cada 5 s;
//   - assina estado, alertas, historico, status e resumo_minuto (da pulseira);
//   - publica ack ("Estou ciente") e avaliacao (confirmar/descartar gatilho);
//   - guarda os ultimos 5 min de leituras do estado (todas as metricas) para
//     o grafico ao vivo;
//   - grava os episodios do historico no banco local (HistoricoLocal ->
//     banco.dart), acumulando alem dos 50 que a pulseira publica e mostrando
//     tudo sem conexao; so aceita historico com origem "pulseira";
//   - grava o resumo de cada minuto (resumo_minuto) no banco, se esta
//     conexao e a que notifica (gravaResumos);
//   - assina comando: a ordem "resetar" do terminal (npm run resetar) apaga
//     os dados locais uma vez por id, confirma em comando/resposta e avisa a
//     tela (avisos -> SnackBar). O mesmo apagarDadosLocais serve ao botao
//     "Apagar dados deste aparelho" (Ajustes).
// Mensagem malformada e descartada sem derrubar o app.
//
// Duas conexoes (docs/app.md, "Notificacoes"): a das telas (papel app) e a
// do servico em primeiro plano, que roda com o app fechado (papel servico,
// em monitor_segundo_plano.dart). Com o servico rodando, SO ELE notifica os
// alertas e publica a presenca do app (online + Last Will); a conexao das
// telas entra sem Last Will e nao notifica. Sem o servico, as telas voltam
// a fazer as duas coisas na hora (definirServicoRodando). O servico assina
// so alertas, historico, status e resumo_minuto (sem o estado de 1
// mensagem/s e sem o comando de reset, que continua com o app aberto). O
// resumo de cada minuto segue a mesma regra de quem notifica: so um dos dois
// grava (gravaResumos). Cada conexao tem a sua
// ligacao com o mesmo banco (WAL); quem grava o que esta em banco.dart.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';
import '../models/metricas.dart';
import '../models/models.dart';
import '../models/sinais.dart';
import 'banco.dart';
import 'historico_local.dart';
import 'importacao_antiga.dart' show chavesAntigas;
import 'notification_service.dart';
import 'regra_de_notificacao.dart';

/// app: a conexao das telas; servico: a do servico em primeiro plano.
enum PapelDaConexao { app, servico }

enum BrokerStatus { naoConfigurado, conectando, conectado, desconectado, erro }

enum Presenca { online, offline, desconhecido }

/// Apaga o que fica fora do MqttService (lembretes, nome, aparencia):
/// PreferenciasLocais.apagarDados.
typedef ApagarDadosLocais = Future<void> Function({required bool manterPreferencias});

/// Resultado de "Confirmar gatilho" / "Descartar" (a mensagem na tela).
enum ResultadoDaAvaliacao {
  /// Publicada para a pulseira (e gravada no app, pendente de confirmacao).
  enviada,

  /// O episodio ja saiu da lista da pulseira: gravada so neste celular.
  soNoCelular,

  /// Sem conexao: nada mudou.
  naoEnviada,
}

class MqttService extends ChangeNotifier {
  MqttService({
    required this.config,
    required this.prefs,
    required this.banco,
    required this.notificacoes,
    this.aoApagarDados,
    this.papel = PapelDaConexao.app,
  })  : _topics = Topics(config),
        _registro = RegistroDeNotificacoes(banco: banco, alertasSonoros: alertasSonorosDoDisco(prefs)),
        historicoLocal = HistoricoLocal(
          banco,
          paraTelas: papel == PapelDaConexao.app,
          guardarHistorico: guardarHistoricoDoDisco(prefs, reler: papel == PapelDaConexao.servico),
        ) {
    historicoLocal.addListener(_avisar);
  }

  final AppConfig config;
  final SharedPreferences prefs;

  /// Banco local (episodios, lembretes, notificados). Esta conexao e so deste
  /// motor Dart; o outro (telas ou servico) abre a sua.
  final BancoPuzzleBand banco;

  /// Historico lido do banco para as telas (consultas por dia/mes).
  final HistoricoLocal historicoLocal;
  final NotificationService notificacoes;
  final ApagarDadosLocais? aoApagarDados;
  final PapelDaConexao papel;
  final Topics _topics;
  final RegistroDeNotificacoes _registro;

  /// SnackBar mostrado quando a ordem do terminal apaga os dados.
  static const avisoDeReset = 'Dados apagados para uma nova apresentação.';

  static const janelaSinais = Duration(minutes: 5); // grafico ao vivo
  static const _estadoMaxAtraso = Duration(seconds: 6); // a pulseira publica 1x/s
  static const _maxAlertas = 50;
  static const _maxObservacao = 200;

  static const _chaveAlertasSonoros = RegistroDeNotificacoes.chaveAlertasSonoros;
  static const _chaveClienteId = 'mqtt_cliente_sufixo';
  static const _chaveResetAplicado = 'reset_aplicado_id';

  MqttServerClient? _client;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? _updatesSub;
  Timer? _novaTentativa;
  Timer? _frescor;
  Timer? _presenca;
  int _tentativas = 0;
  bool _conectando = false;
  bool _parado = false;
  bool _descartado = false;

  BrokerStatus _brokerStatus = BrokerStatus.conectando;
  String? _ultimoErro;
  Presenca _pulseira = Presenca.desconhecido;
  EstadoAtual? _estado;
  DateTime? _estadoEm;
  bool _aoVivoAnterior = false;
  final JanelaDeSinais _sinais = JanelaDeSinais(duracao: janelaSinais);
  final List<Alerta> _alertas = [];
  bool _historicoNestaSessao = false;
  final Map<String, DateTime> _cienteLocal = {};
  bool _alertasSonoros = true;
  bool _servicoRodando = false;
  final StreamController<String> _avisos = StreamController<String>.broadcast();
  Future<void>? _reset;

  // -------------------------------------------------------------------------
  // Leitura (telas)
  // -------------------------------------------------------------------------

  BrokerStatus get brokerStatus => _brokerStatus;
  String? get ultimoErro => _ultimoErro;
  Presenca get pulseira => _brokerStatus == BrokerStatus.conectado ? _pulseira : Presenca.desconhecido;
  EstadoAtual? get estado => _estado;
  DateTime? get estadoRecebidoEm => _estadoEm;

  /// A pulseira esta publicando o estado agora (o modelo roda nela).
  bool get estadoAoVivo =>
      _brokerStatus == BrokerStatus.conectado &&
      _estadoEm != null &&
      DateTime.now().difference(_estadoEm!) <= _estadoMaxAtraso;

  /// Episodio em andamento segundo o estado ao vivo (null se nao ha).
  EpisodioAtivo? get episodioAtivo => estadoAoVivo ? _estado?.episodio : null;

  /// Leituras ao vivo dos ultimos 5 minutos (todas as metricas, a
  /// probabilidade e o nivel), a mais antiga primeiro.
  List<AmostraSinais> get sinaisRecentes => _sinais.amostras;
  List<Alerta> get alertas => List.unmodifiable(_alertas);

  /// Ultima vez que chegou uma lista da pulseira (salva no banco).
  DateTime? get historicoRecebidoEm => historicoLocal.recebidoEm;

  /// Historico recebido nesta sessao e broker conectado (senao e o que esta
  /// salvo no banco).
  bool get historicoAoVivo => _historicoNestaSessao && _brokerStatus == BrokerStatus.conectado;

  bool get alertasSonoros => _alertasSonoros;

  /// Mensagens curtas para a tela (SnackBar), como o aviso do reset.
  Stream<String> get avisos => _avisos.stream;

  /// O servico em primeiro plano esta rodando (so faz sentido no papel app).
  bool get servicoRodando => _servicoRodando;

  /// Esta conexao notifica os alertas? O servico sempre; o app so sem o
  /// servico (quemNotifica).
  bool get notificaAlertas =>
      papel == PapelDaConexao.servico || quemNotifica(servicoRodando: _servicoRodando) == QuemNotifica.app;

  /// Esta conexao grava o resumo de cada minuto (resumo_minuto)? A mesma
  /// regra de quem notifica: o servico quando esta rodando, senao o app.
  bool get gravaResumos => notificaAlertas;

  /// Esta conexao publica a presenca do app ("online" + Last Will "offline")?
  /// A mesma regra: um so dono, para fechar as telas nao marcar "offline"
  /// com o servico ainda monitorando.
  bool get publicaPresenca => notificaAlertas;

  /// O app (papel app) soube que o servico comecou ou parou. Parou: as telas
  /// voltam a notificar e a publicar "online" na hora, e reconectam com o
  /// Last Will. Comecou: deixam de fazer as duas coisas e reconectam sem o
  /// Last Will (o "offline" de uma desconexao das telas nao vale mais).
  void definirServicoRodando(bool rodando) {
    if (papel != PapelDaConexao.app || rodando == _servicoRodando) return;
    _servicoRodando = rodando;
    if (publicaPresenca) {
      _publicarPresenca();
    } else {
      _presenca?.cancel();
    }
    final client = _client;
    if (!_parado && !_descartado && config.isValid && client != null && !_conectando) {
      _tentativas = 0;
      _conectar(); // o Last Will so muda numa conexao nova
    }
    _avisar();
  }

  /// Id da ultima ordem de reset aplicada (null: nenhuma).
  String? get resetAplicado => prefs.getString(_chaveResetAplicado);

  /// Reset em andamento (apagando), para os testes esperarem.
  @visibleForTesting
  Future<void>? get resetEmAndamento => _reset;

  /// Quando o cuidador marcou "Estou ciente" (confirmado pela pulseira ou local).
  DateTime? cienteEm(String episodioId) {
    final ativo = _estado?.episodio;
    if (ativo != null && ativo.id == episodioId && ativo.vistoEm != null) return ativo.vistoEm;
    return _cienteLocal[episodioId];
  }

  // -------------------------------------------------------------------------
  // Ciclo de vida
  // -------------------------------------------------------------------------

  Future<void> iniciar() async {
    _carregarPreferencias();
    if (!config.isValid) {
      _brokerStatus = BrokerStatus.naoConfigurado;
      _ultimoErro = 'Configuração ausente: ${config.problems.join(', ')}. '
          'Rode com --dart-define-from-file=env.json (ver docs/app.md).';
      _avisar();
      return;
    }
    _frescor = Timer.periodic(const Duration(seconds: 2), (_) => _verificarFrescor());
    await _conectar();
  }

  /// App voltou para o primeiro plano: rele o historico do banco (o servico
  /// pode ter gravado episodios com o app fechado) e reconecta na hora se
  /// estava sem conexao.
  void retomar() {
    unawaited(historicoLocal.recarregar());
    if (_parado || _conectando || !config.isValid) return;
    if (_brokerStatus == BrokerStatus.desconectado || _brokerStatus == BrokerStatus.erro) {
      _tentativas = 0;
      _conectar();
    }
  }

  /// Saida normal: publica "offline" antes de desconectar (o DISCONNECT
  /// limpo nao dispara o Last Will) - so se esta conexao for a dona da
  /// presenca. `semOffline`: o servico parado pelo tutor com o app aberto
  /// (as telas assumem a presenca; um "offline" atrasado apagaria o "online").
  Future<void> parar({bool semOffline = false}) async {
    if (_parado) return;
    _parado = true;
    _novaTentativa?.cancel();
    _presenca?.cancel();
    _frescor?.cancel();
    final client = _client;
    if (client != null && _conectado(client) && publicaPresenca && !semOffline) {
      publicarTexto(_topics.appStatus, 'offline', MqttQos.atLeastOnce, retain: true);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    try {
      client?.disconnect();
    } catch (_) {}
  }

  @override
  void dispose() {
    _descartado = true;
    _novaTentativa?.cancel();
    _presenca?.cancel();
    _frescor?.cancel();
    _updatesSub?.cancel();
    _avisos.close();
    historicoLocal
      ..removeListener(_avisar)
      ..dispose();
    try {
      _client?.disconnect();
    } catch (_) {}
    super.dispose();
  }

  void _avisar() {
    if (!_descartado) notifyListeners();
  }

  // -------------------------------------------------------------------------
  // Conexao
  // -------------------------------------------------------------------------

  String get _clienteId {
    var sufixo = prefs.getString(_chaveClienteId);
    if (sufixo == null) {
      final r = Random.secure();
      sufixo = List.generate(6, (_) => r.nextInt(16).toRadixString(16)).join();
      prefs.setString(_chaveClienteId, sufixo);
    }
    // Id fixo por instalacao: numa reconexao o broker derruba a sessao antiga
    // (meio aberta) em vez de manter duas. O servico usa outro id: as duas
    // conexoes convivem.
    return 'puzzleband-app-${config.childId}-$sufixo${papel == PapelDaConexao.servico ? '-svc' : ''}';
  }

  MqttServerClient _criarCliente() {
    final id = _clienteId;
    final client = MqttServerClient.withPort(config.host, id, config.port)
      ..secure = true // TLS (8883); certificado do EMQX Cloud validado pelas CAs do sistema
      ..keepAlivePeriod = 15
      ..disconnectOnNoResponsePeriod = 10 // sem PINGRESP em 10 s: reconecta
      ..connectTimeoutPeriod = 10000
      ..autoReconnect = true
      ..resubscribeOnAutoReconnect = true
      ..onAutoReconnect = _aoIniciarReconexao
      ..onAutoReconnected = _aoConectar;
    client.setProtocolV311();
    client.logging(on: false);
    var conexao = MqttConnectMessage().withClientIdentifier(id).startClean();
    if (publicaPresenca) {
      conexao = conexao
          .withWillTopic(_topics.appStatus)
          .withWillMessage('offline')
          .withWillQos(MqttQos.atLeastOnce)
          .withWillRetain();
    }
    client.connectionMessage = conexao.authenticateAs(config.user, config.pass);
    return client;
  }

  bool _conectado(MqttServerClient client) =>
      client.connectionStatus?.state == MqttConnectionState.connected;

  Future<void> _conectar() async {
    if (_conectando || _parado) return;
    _conectando = true;
    await _updatesSub?.cancel();
    _updatesSub = null;
    final antigo = _client;
    if (antigo != null) {
      // o cliente antigo nao pode mais mexer no status nem agendar tentativas
      antigo
        ..onDisconnected = null
        ..onAutoReconnect = null
        ..onAutoReconnected = null;
      try {
        antigo.disconnect();
      } catch (_) {}
    }
    _novaTentativa?.cancel();

    _brokerStatus = BrokerStatus.conectando;
    _avisar();

    final client = _criarCliente();
    _client = client;
    Object? falha;
    try {
      await client.connect();
    } catch (e) {
      falha = e;
    }
    _conectando = false;

    if (_parado || _descartado) {
      try {
        client.disconnect();
      } catch (_) {}
      return;
    }

    if (_conectado(client)) {
      _tentativas = 0;
      client.onDisconnected = _aoDesconectar;
      _updatesSub = client.updates?.listen(_aoReceber);
      if (papel == PapelDaConexao.app) client.subscribe(_topics.estado, MqttQos.atMostOnce);
      client.subscribe(_topics.alertas, MqttQos.atLeastOnce);
      client.subscribe(_topics.historico, MqttQos.atLeastOnce);
      client.subscribe(_topics.status, MqttQos.atLeastOnce);
      client.subscribe(_topics.resumoMinuto, MqttQos.atLeastOnce);
      if (papel == PapelDaConexao.app) client.subscribe(_topics.comando, MqttQos.atLeastOnce);
      _aoConectar();
    } else {
      // le o motivo antes do disconnect (que pode limpar o status do cliente)
      final autenticacao = _falhaDeAutenticacao(client);
      _ultimoErro = _descreverFalha(client, falha);
      client
        ..onAutoReconnect = null
        ..onAutoReconnected = null;
      try {
        client.disconnect();
      } catch (_) {}
      _brokerStatus = BrokerStatus.erro;
      _avisar();
      _agendarNovaTentativa(autenticacao: autenticacao);
    }
  }

  void _aoConectar() {
    _ultimoErro = null;
    _brokerStatus = BrokerStatus.conectado;
    iniciarPresenca();
    _avisar();
  }

  @visibleForTesting
  void iniciarPresenca() {
    _presenca?.cancel();
    if (!publicaPresenca || _parado || _descartado) return;
    _publicarPresenca();
    // O painel expira a presenca apos 15 s sem sinal.
    _presenca = Timer.periodic(const Duration(seconds: 5), (_) {
      if (publicaPresenca) _publicarPresenca();
    });
  }

  void _aoIniciarReconexao() {
    _brokerStatus = BrokerStatus.conectando;
    _pulseira = Presenca.desconhecido;
    _presenca?.cancel();
    _avisar();
  }

  void _aoDesconectar() {
    if (_parado || _descartado) return;
    _presenca?.cancel();
    _brokerStatus = BrokerStatus.desconectado;
    _pulseira = Presenca.desconhecido;
    _avisar();
    _agendarNovaTentativa();
  }

  void _agendarNovaTentativa({bool autenticacao = false}) {
    if (_parado || _descartado) return;
    const atrasos = [2, 5, 10, 20, 30];
    final segundos = autenticacao ? 60 : atrasos[min(_tentativas, atrasos.length - 1)];
    _tentativas += 1;
    _novaTentativa?.cancel();
    _novaTentativa = Timer(Duration(seconds: segundos), _conectar);
  }

  bool _falhaDeAutenticacao(MqttServerClient client) {
    final codigo = client.connectionStatus?.returnCode;
    return codigo == MqttConnectReturnCode.badUsernameOrPassword ||
        codigo == MqttConnectReturnCode.notAuthorized;
  }

  String _descreverFalha(MqttServerClient client, Object? falha) {
    if (_falhaDeAutenticacao(client)) {
      return 'Usuário ou senha recusados pelo broker (confira MQTT_USER e MQTT_PASS no env.json).';
    }
    if (falha is SocketException) return 'Sem rede ou broker inacessível (${falha.message}).';
    if (falha is HandshakeException) return 'Falha no TLS com o broker (${falha.message}).';
    if (falha != null) return 'Falha ao conectar: $falha';
    return 'Não foi possível conectar ao broker.';
  }

  // -------------------------------------------------------------------------
  // Recebimento
  // -------------------------------------------------------------------------

  void _aoReceber(List<MqttReceivedMessage<MqttMessage>> lote) {
    var mudou = false;
    for (final recebida in lote) {
      final mensagem = recebida.payload;
      if (mensagem is! MqttPublishMessage) continue;
      try {
        final texto = utf8.decode(mensagem.payload.message, allowMalformed: true);
        final retida = mensagem.header?.retain ?? false;
        mudou = _tratar(recebida.topic, texto, retida: retida) || mudou;
      } catch (e) {
        debugPrint('Mensagem descartada em ${recebida.topic}: $e');
      }
    }
    if (mudou) _avisar();
  }

  /// Como uma mensagem chegando do broker (avisa a tela se algo mudou).
  /// Devolve true se algo mudou na tela.
  @visibleForTesting
  bool tratarMensagem(String topico, String texto, {bool retida = false}) {
    final mudou = _tratar(topico, texto, retida: retida);
    if (mudou) _avisar();
    return mudou;
  }

  bool _tratar(String topico, String texto, {required bool retida}) {
    if (topico == _topics.estado) return _tratarEstado(texto, retida);
    if (topico == _topics.alertas) return _tratarAlerta(texto);
    if (topico == _topics.historico) return _tratarHistorico(texto);
    if (topico == _topics.comando) return _tratarComando(texto);
    if (topico == _topics.resumoMinuto) return _tratarResumoMinuto(texto);
    if (topico == _topics.status) {
      final online = parseOnline(texto);
      if (online == null) return false;
      _pulseira = online ? Presenca.online : Presenca.offline;
      return true;
    }
    return false;
  }

  bool _tratarEstado(String texto, bool retida) {
    final novo = EstadoAtual.tryParse(texto);
    if (novo == null) return false;
    final agora = DateTime.now();
    // Mensagem retida pode ser velha (pulseira desligada): vale o horario dela.
    var referencia = agora;
    if (retida) {
      final ts = novo.timestamp;
      referencia = ts == null ? DateTime.fromMillisecondsSinceEpoch(0) : (ts.isAfter(agora) ? agora : ts);
    }
    _estado = novo;
    _estadoEm = referencia;
    _aoVivoAnterior = estadoAoVivo;
    // Se o estado repete a mesma leitura, ela nao entra de novo
    _sinais.registrar(novo, agora, aoVivo: estadoAoVivo);
    return true;
  }

  bool _tratarAlerta(String texto) {
    final alerta = Alerta.tryParse(texto);
    if (alerta == null) return false;
    _alertas.insert(0, alerta);
    if (_alertas.length > _maxAlertas) _alertas.removeRange(_maxAlertas, _alertas.length);
    if (notificaAlertas) _notificacaoPendente = _notificarEmOrdem(alerta);
    return true;
  }

  // Uma decisao de cada vez (le e grava a lista de notificados no disco):
  // dois alertas seguidos do mesmo episodio nao notificam os dois.
  Future<void> _notificacaoPendente = Future.value();
  Future<void> _notificarEmOrdem(Alerta alerta) async {
    try {
      await _notificacaoPendente;
    } catch (_) {}
    try {
      final mostrou = await notificarAlerta(alerta, _registro, notificacoes);
      // Diagnostico (logcat, tag "flutter"): quem notificou cada alerta
      if (mostrou) debugPrint('Puzzle Band: alerta ${alerta.nivel.codigo} notificado pelo ${papel.name} (${alerta.episodioId})');
    } catch (e) {
      debugPrint('Falha ao notificar: $e');
    }
  }

  /// Para os testes esperarem a notificacao (a decisao le o disco).
  @visibleForTesting
  Future<void> get notificacoesPendentes => _notificacaoPendente;

  bool _tratarHistorico(String texto) {
    // So a pulseira publica o historico: outra origem nao entra no banco
    if (!historicoDaPulseira(texto)) return false;
    final lista = parseHistorico(texto);
    if (lista == null) return false;
    _historicoNestaSessao = true;
    // Upsert pelo id; quem saiu da lista de 50 continua no banco, e uma lista
    // vazia nao apaga nada (so o reset apaga)
    unawaited(historicoLocal.receberDaPulseira(lista, DateTime.now()));
    return true;
  }

  /// Resumo de minutos da pulseira: so quem notifica grava (a outra
  /// conexao recebe e descarta). Nada muda na tela.
  bool _tratarResumoMinuto(String texto) {
    if (!gravaResumos) return false;
    final minutos = parseResumoMinuto(texto);
    if (minutos == null || minutos.isEmpty) return false;
    unawaited(historicoLocal.receberResumos(minutos, DateTime.now()));
    return false;
  }

  /// Para os testes esperarem as gravacoes no banco.
  @visibleForTesting
  Future<void> get gravacoesPendentes => historicoLocal.ocioso;

  // -------------------------------------------------------------------------
  // Ordem de reset (npm run resetar) e "Apagar dados deste aparelho"
  // -------------------------------------------------------------------------

  /// A ordem e retida: chega a cada conexao. So a de id novo apaga; o id e
  /// gravado ANTES de apagar, para uma repeticao (QoS 1, reconexao) no meio
  /// da limpeza nao aplicar de novo. A limpeza avisa a tela sozinha.
  bool _tratarComando(String texto) {
    final comando = ComandoResetar.tryParse(texto);
    if (comando == null || comando.id == resetAplicado) return false;
    prefs.setString(_chaveResetAplicado, comando.id);
    _reset = _aplicarReset(comando);
    return false;
  }

  Future<void> _aplicarReset(ComandoResetar comando) async {
    await apagarDadosLocais(manterPreferencias: comando.manterPreferencias);
    publicarTexto(_topics.comandoResposta, respostaDoComando(comando.id), MqttQos.atLeastOnce);
    if (!_descartado) _avisos.add(avisoDeReset);
    // O historico (ou estado) retido de DEPOIS do reset pode ter chegado
    // antes da ordem e acabou de ser apagado: assinar de novo faz o broker
    // reentregar os retidos atuais.
    final client = _client;
    if (client != null && _conectado(client)) {
      try {
        client.resubscribe();
      } catch (e) {
        debugPrint('Falha ao assinar de novo depois do reset: $e');
      }
    }
  }

  /// Apaga o que este celular guarda: os episodios e os episodios ja
  /// notificados (tabelas do banco), os alertas recebidos, o "Estou ciente"
  /// local, o buffer dos graficos e o estado, e (via [aoApagarDados]) os
  /// lembretes com os avisos agendados. Com `manterPreferencias` false,
  /// tambem volta ao padrao os alertas sonoros, o nome da crianca e a
  /// aparencia.
  Future<void> apagarDadosLocais({required bool manterPreferencias}) async {
    _historicoNestaSessao = false;
    _alertas.clear();
    _cienteLocal.clear();
    _sinais.limpar();
    _estado = null;
    _estadoEm = null;
    _aoVivoAnterior = false;
    if (!manterPreferencias) _alertasSonoros = true;
    _avisar();
    await historicoLocal.apagar();
    // Chaves de antes do banco, se a importacao ainda nao tiver rodado
    for (final chave in chavesAntigas) {
      await prefs.remove(chave);
    }
    if (!manterPreferencias) await prefs.remove(_chaveAlertasSonoros);
    await aoApagarDados?.call(manterPreferencias: manterPreferencias);
  }

  void _verificarFrescor() {
    final agora = estadoAoVivo;
    if (agora != _aoVivoAnterior) {
      _aoVivoAnterior = agora;
      _avisar();
    }
  }

  // -------------------------------------------------------------------------
  // Publicacao
  // -------------------------------------------------------------------------

  /// Publica se conectado; false sem conexao. Os testes sobrescrevem para
  /// ver o que seria publicado.
  @protected
  bool publicarTexto(String topico, String texto, MqttQos qos, {bool retain = false}) {
    final client = _client;
    if (client == null || !_conectado(client)) return false;
    final builder = MqttClientPayloadBuilder()..addUTF8String(texto);
    try {
      client.publishMessage(topico, qos, builder.payload!, retain: retain);
      return true;
    } catch (e) {
      debugPrint('Falha ao publicar em $topico: $e');
      return false;
    }
  }

  void _publicarPresenca() {
    final texto = jsonEncode({'status': 'online', 'timestamp': _agoraIso(DateTime.now())});
    publicarTexto(_topics.appStatus, texto, MqttQos.atLeastOnce, retain: true);
  }

  String _agoraIso(DateTime agora) => agora.toUtc().toIso8601String();

  /// "Estou ciente" -> `puzzleband/<id>/ack`. Devolve false sem conexao.
  bool enviarCiente(String episodioId) {
    final agora = DateTime.now();
    final ok = publicarTexto(
      _topics.ack,
      jsonEncode({'episodio_id': episodioId, 'timestamp': _agoraIso(agora), 'origem': 'app'}),
      MqttQos.atLeastOnce,
    );
    if (ok) {
      _cienteLocal[episodioId] = agora;
      _avisar();
    }
    return ok;
  }

  /// Confirmar/descartar gatilho -> `puzzleband/<id>/avaliacao`, como antes.
  /// O banco ja mostra a avaliacao (pendente de confirmacao, ate a pulseira
  /// devolver o mesmo `avaliacao_em` ao republicar o historico). Um episodio
  /// que ja saiu da lista da pulseira nao e publicado: a avaliacao fica so
  /// neste celular (a pulseira nao o republica mais), sem erro e sem
  /// precisar de conexao.
  ResultadoDaAvaliacao enviarAvaliacao(Episodio episodio, Avaliacao avaliacao, String observacao) {
    if (avaliacao == Avaliacao.pendente) return ResultadoDaAvaliacao.naoEnviada;
    var obs = observacao.trim();
    if (obs.length > _maxObservacao) obs = obs.substring(0, _maxObservacao);
    final agora = DateTime.now();
    if (!episodio.naPulseira) {
      unawaited(historicoLocal.avaliar(episodio, avaliacao, obs, agora));
      return ResultadoDaAvaliacao.soNoCelular;
    }
    final ok = publicarTexto(
      _topics.avaliacao,
      jsonEncode({
        'episodio_id': episodio.id,
        'avaliacao': avaliacao.codigo,
        'observacao': obs,
        'origem': 'app',
        'timestamp': _agoraIso(agora),
      }),
      MqttQos.atLeastOnce,
    );
    if (!ok) return ResultadoDaAvaliacao.naoEnviada;
    unawaited(historicoLocal.avaliar(episodio, avaliacao, obs, agora));
    return ResultadoDaAvaliacao.enviada;
  }

  Future<void> definirAlertasSonoros(bool ligado) async {
    _alertasSonoros = ligado;
    _avisar();
    await prefs.setBool(_chaveAlertasSonoros, ligado);
  }

  // -------------------------------------------------------------------------
  // Preferencias (shared_preferences)
  // -------------------------------------------------------------------------

  void _carregarPreferencias() {
    _alertasSonoros = prefs.getBool(_chaveAlertasSonoros) ?? true;
  }
}
