// Tela de abertura: a animacao do logo (assets/abertura/puzzle-band-splash.json,
// Lottie de 100 quadros a 60 fps) enquanto o app prepara o banco, as
// preferencias e o MQTT (main.dart). Regras:
// - a animacao nunca atrasa o app: toca uma vez, segura o ultimo quadro por
//   300 ms e so entao, com o app pronto, faz um fade de 250 ms para ele;
// - limite de 3 s: passou disso, sai da animacao de qualquer jeito (se o app
//   ainda nao estiver pronto, fica so o fundo com um indicador de espera);
// - arquivo que nao carrega: sem animacao, so o fundo;
// - "Remover animacoes" ligado: o ultimo quadro parado;
// - aberto pelo toque numa notificacao de alerta: sem animacao.
// O fundo e o mesmo da splash do Android (values/ e values-night/), do tema
// claro ou escuro do sistema: a preferencia de aparencia do app ainda nao foi
// lida quando a abertura comeca.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';

import '../theme/app_theme.dart';

class AberturaDoApp extends StatefulWidget {
  const AberturaDoApp({
    super.key,
    required this.app,
    this.pularAnimacao = false,
    this.composicao,
    this.arquivo = caminhoDaAnimacao,
  });

  static const caminhoDaAnimacao = 'assets/abertura/puzzle-band-splash.json';

  /// Fim da animacao: o ultimo quadro desenhado (o lottie termina o arquivo
  /// em 99,99, antes do quadro 100 em que as camadas acabam).
  static const progressoFinal = 1.0;
  static const parado = Duration(milliseconds: 300);
  static const fade = Duration(milliseconds: 250);
  static const limite = Duration(seconds: 3);

  /// O app pronto (a arvore com os servicos ja carregados). Erro: mensagem.
  final Future<Widget> app;

  /// Aberto pelo toque numa notificacao de alerta: sem animacao.
  final bool pularAnimacao;

  /// Animacao ja carregada (testes). Sem ela, carrega [arquivo].
  final LottieComposition? composicao;
  final String arquivo;

  @override
  State<AberturaDoApp> createState() => _AberturaDoAppState();
}

enum _Fase { abrindo, saindo, fora }

class _AberturaDoAppState extends State<AberturaDoApp> with TickerProviderStateMixin {
  late final AnimationController _animacao = AnimationController(vsync: this);
  // Os fades de entrada e saida sao so de opacidade: mantem os 250 ms mesmo
  // com "Remover animacoes" (o padrao do Flutter os encurtaria a quase zero)
  late final AnimationController _entrada = AnimationController(
      vsync: this, duration: AberturaDoApp.fade, animationBehavior: AnimationBehavior.preserve);
  late final AnimationController _saida = AnimationController(
      vsync: this, duration: AberturaDoApp.fade, value: 1, animationBehavior: AnimationBehavior.preserve);

  LottieComposition? _composicao;
  bool _semAnimacao = false;
  bool _reduzido = false;
  bool _comecou = false;

  /// Animacao (ou o fundo sozinho) cumpriu a sua parte.
  bool _animacaoPronta = false;
  bool _estourou = false;
  Widget? _app;
  Object? _erro;
  _Fase _fase = _Fase.abrindo;
  Timer? _limite;
  Timer? _parado;

  @override
  void initState() {
    super.initState();
    // O limite conta do primeiro quadro da abertura e ja inclui o fade final
    _limite = Timer(AberturaDoApp.limite - AberturaDoApp.fade, () {
      if (!mounted) return;
      setState(() => _estourou = true);
      _talvezSair();
    });
    widget.app.then((app) {
      if (!mounted) return;
      _app = app;
      _talvezSair();
    }, onError: (Object e, StackTrace s) {
      debugPrint('Falha ao abrir o app: $e\n$s');
      if (!mounted) return;
      setState(() => _erro = e);
    });
    if (widget.pularAnimacao) {
      _semAnimacao = true;
      _animacaoPronta = true;
    } else if (widget.composicao != null) {
      _composicao = widget.composicao;
    } else {
      _carregar();
    }
  }

  Future<void> _carregar() async {
    try {
      final c = await AssetLottie(widget.arquivo).load().timeout(AberturaDoApp.limite);
      if (!mounted) return;
      setState(() => _composicao = c);
      _comecarSePossivel();
    } catch (e) {
      debugPrint('Animacao de abertura indisponivel: $e');
      if (!mounted) return;
      setState(() {
        _semAnimacao = true;
        _animacaoPronta = true;
      });
      _talvezSair();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // "Remover animacoes" do Android (a abertura vem antes de qualquer
    // MediaQuery: le direto da janela, como o MediaQuery.disableAnimations)
    _reduzido = View.of(context).platformDispatcher.accessibilityFeatures.disableAnimations;
    _comecarSePossivel();
  }

  void _comecarSePossivel() {
    if (_comecou || _semAnimacao || _composicao == null) return;
    _comecou = true;
    if (_reduzido) {
      // Sem movimento: o ultimo quadro direto, so com o fade de entrada
      _animacao.value = AberturaDoApp.progressoFinal;
      _entrada.forward().whenComplete(_terminouAnimacao);
    } else {
      _entrada.value = 1;
      _animacao
          .animateTo(AberturaDoApp.progressoFinal, duration: _composicao!.duration)
          .whenComplete(() => _parado = Timer(AberturaDoApp.parado, _terminouAnimacao));
    }
  }

  void _terminouAnimacao() {
    if (!mounted) return;
    _animacaoPronta = true;
    _talvezSair();
  }

  void _talvezSair() {
    if (!mounted || _fase != _Fase.abrindo || _app == null) return;
    if (!_animacaoPronta && !_estourou) return;
    _limite?.cancel();
    _animacao.stop();
    setState(() => _fase = _Fase.saindo);
    if (widget.pularAnimacao) {
      // Veio de um alerta: direto, sem fade
      setState(() => _fase = _Fase.fora);
      return;
    }
    _saida.reverse().whenComplete(() {
      if (mounted) setState(() => _fase = _Fase.fora);
    });
  }

  @override
  void dispose() {
    _limite?.cancel();
    _parado?.cancel();
    _animacao.dispose();
    _entrada.dispose();
    _saida.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = _app;
    return Stack(
      textDirection: TextDirection.ltr,
      fit: StackFit.expand,
      children: [
        if (app != null && _fase != _Fase.abrindo) KeyedSubtree(key: const ValueKey('app'), child: app),
        if (_fase != _Fase.fora)
          IgnorePointer(
            ignoring: _fase == _Fase.saindo,
            child: FadeTransition(
              opacity: _saida,
              child: TelaDeAbertura(
                composicao: _semAnimacao ? null : _composicao,
                animacao: _animacao,
                entrada: _entrada,
                esperando: _estourou && app == null && _erro == null,
                erro: _erro,
              ),
            ),
          ),
      ],
    );
  }
}

/// O que a abertura desenha: o fundo do tema do sistema e, no centro da area
/// segura, a animacao. Sem [composicao], so o fundo.
class TelaDeAbertura extends StatelessWidget {
  const TelaDeAbertura({
    super.key,
    required this.composicao,
    required this.animacao,
    required this.entrada,
    this.esperando = false,
    this.erro,
  });

  final LottieComposition? composicao;
  final Animation<double> animacao;
  final Animation<double> entrada;
  final bool esperando;
  final Object? erro;

  /// O corpo do icone ocupa 32% da largura (no maximo 220). O encaixe
  /// amarelo ocupa mais espaco enquanto o icone aparece sozinho e se
  /// recolhe no Lottie quando entram as letras.
  static Size tamanhoDaAnimacao(double larguraDaTela) {
    final larguraIcone = math.min(larguraDaTela * 0.32, 220.0);
    final largura = larguraIcone * 2.2309;
    return Size(largura, largura / 2);
  }

  @override
  Widget build(BuildContext context) {
    // Antes do MaterialApp nao ha MediaQuery: vem direto da janela
    return MediaQuery.fromView(
      view: View.of(context),
      child: Builder(builder: (context) {
        final brilho = MediaQuery.platformBrightnessOf(context);
        final cores = brilho == Brightness.dark ? CoresApp.escuro : CoresApp.claro;
        final tamanho = tamanhoDaAnimacao(MediaQuery.sizeOf(context).width);
        final c = composicao;
        Widget? centro;
        if (erro != null) {
          centro = Padding(
            padding: const EdgeInsets.all(32),
            child: Text(
              'Não foi possível abrir o Puzzle Band. Feche o app e abra de novo.',
              textAlign: TextAlign.center,
              style: TextStyle(color: cores.tinta, fontSize: 18, fontFamily: 'AtkinsonHyperlegibleNext'),
            ),
          );
        } else if (esperando) {
          centro = Semantics(
            label: 'Abrindo o Puzzle Band',
            child: SizedBox.square(
              dimension: 32,
              child: CircularProgressIndicator(color: cores.primaria, strokeWidth: 3),
            ),
          );
        } else if (c != null) {
          centro = FadeTransition(
            opacity: entrada,
            child: Semantics(
              label: 'Puzzle Band',
              image: true,
              child: SizedBox.fromSize(
                size: tamanho,
                child: Lottie(composition: c, controller: animacao, fit: BoxFit.contain),
              ),
            ),
          );
        }
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: AppTheme.barrasDoSistema(brilho),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: ColoredBox(
              color: cores.fundo,
              child: SafeArea(child: Center(child: centro)),
            ),
          ),
        );
      }),
    );
  }
}
