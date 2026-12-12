// Tela de abertura (lib/screens/abertura.dart): tempos, "Remover animacoes",
// abertura pela notificacao, falhas, cores, centralizacao nos tres tamanhos de
// tela e a regra da primeira tela. Imagens em test/goldens/abertura_*.png:
//   flutter test --update-goldens test/abertura_test.dart
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:puzzleband/main.dart';
import 'package:puzzleband/screens/abertura.dart';
import 'package:puzzleband/services/app_scope.dart';
import 'package:puzzleband/services/configuracao_de_alertas.dart';
import 'package:puzzleband/services/notification_service.dart';
import 'package:puzzleband/services/preferencias_locais.dart';
import 'package:puzzleband/theme/cores.dart';

import 'apoio/cenarios.dart';
import 'apoio/fontes.dart';
import 'apoio/sistema_falso.dart';

const _app = Directionality(textDirection: TextDirection.ltr, child: Text('APP'));

late LottieComposition _composicao;

void tela(WidgetTester tester, Size tamanho) {
  tester.view.physicalSize = tamanho * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

/// Abre a abertura com a animacao ja carregada.
Future<void> abrir(WidgetTester tester, Future<Widget> app, {bool pular = false, Size tamanho = const Size(390, 844)}) async {
  tela(tester, tamanho);
  await tester.pumpWidget(AberturaDoApp(app: app, pularAnimacao: pular, composicao: _composicao));
}

Lottie lottie(WidgetTester tester) => tester.widget<Lottie>(find.byType(Lottie));

Color fundo(WidgetTester tester) => tester
    .widget<ColoredBox>(find.descendant(of: find.byType(TelaDeAbertura), matching: find.byType(ColoredBox)).first)
    .color;

/// Avanca o relogio falso em passos de um quadro (60 fps).
Future<void> avancar(WidgetTester tester, Duration tempo) async {
  final fim = tester.binding.clock.now().add(tempo);
  while (tester.binding.clock.now().isBefore(fim)) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  setUpAll(() async {
    await carregarFontes();
    _composicao = (await AssetLottie(AberturaDoApp.caminhoDaAnimacao).load());
  });

  test('o arquivo da animacao: 60 fps, quadros 0 a 100, 1600 x 800, sem fundo proprio', () {
    expect(_composicao.frameRate, 60);
    expect(_composicao.startFrame, 0);
    expect(_composicao.endFrame, closeTo(100, 0.011));
    expect([_composicao.bounds.width, _composicao.bounds.height], [1600, 800]);
    expect(_composicao.duration.inMilliseconds, closeTo(1666, 1));
  });

  test('so as notificacoes de alerta pulam a animacao', () {
    expect(NotificationService.ehPayloadDeAlerta('ep_4'), isTrue);
    expect(NotificationService.ehPayloadDeAlerta(NotificationService.payloadConfigurarAlertas), isFalse);
    expect(NotificationService.ehPayloadDeAlerta(null), isFalse, reason: 'lembretes nao tem payload');
    expect(NotificationService.ehPayloadDeAlerta(''), isFalse);
  });

  testWidgets('app pronto antes: toca ate o quadro 99, segura 300 ms e entra com fade de 250 ms (2,2 s)',
      (tester) async {
    await abrir(tester, Future.value(_app));
    expect(lottie(tester).controller!.value, 0, reason: 'comeca no quadro 0 (so o fundo, igual a splash nativa)');

    await avancar(tester, const Duration(milliseconds: 1670));
    expect(lottie(tester).controller!.value, closeTo(AberturaDoApp.progressoFinal, 1e-9), reason: 'parado no 99');
    expect(find.text('APP'), findsNothing, reason: 'ainda segurando o ultimo quadro');

    await avancar(tester, const Duration(milliseconds: 320));
    expect(find.text('APP'), findsOneWidget, reason: 'o fade comecou: o app ja esta por baixo');
    expect(find.byType(TelaDeAbertura), findsOneWidget);

    await avancar(tester, const Duration(milliseconds: 260));
    expect(find.byType(TelaDeAbertura), findsNothing, reason: 'em cerca de 2,2 s a abertura saiu');
    expect(find.text('APP'), findsOneWidget);
  });

  testWidgets('app demora: a animacao nao trava nada; aos 3 s sai e fica so a espera ate o app ficar pronto',
      (tester) async {
    final app = Completer<Widget>();
    await abrir(tester, app.future);
    await avancar(tester, const Duration(milliseconds: 2500));
    expect(find.byType(Lottie), findsOneWidget, reason: 'segurando o quadro 99');
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await avancar(tester, const Duration(milliseconds: 300));
    expect(find.byType(Lottie), findsNothing, reason: 'passou do limite: sem animacao');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    app.complete(_app);
    await tester.pump();
    await avancar(tester, const Duration(milliseconds: 300));
    expect(find.byType(TelaDeAbertura), findsNothing);
    expect(find.text('APP'), findsOneWidget);
  });

  testWidgets('app fica pronto no meio da animacao: espera so o fim dela', (tester) async {
    final app = Completer<Widget>();
    await abrir(tester, app.future);
    await avancar(tester, const Duration(milliseconds: 800));
    app.complete(_app);
    await avancar(tester, const Duration(milliseconds: 1100));
    expect(find.text('APP'), findsNothing);
    await avancar(tester, const Duration(milliseconds: 600));
    expect(find.byType(TelaDeAbertura), findsNothing);
    expect(find.text('APP'), findsOneWidget);
  });

  testWidgets('arquivo da animacao que nao carrega: sem animacao, entra assim que o app fica pronto', (tester) async {
    tela(tester, const Size(390, 844));
    await tester.pumpWidget(AberturaDoApp(app: Future.value(_app), arquivo: 'assets/abertura/nao-existe.json'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(find.byType(Lottie), findsNothing);
    await avancar(tester, const Duration(milliseconds: 300));
    expect(find.byType(TelaDeAbertura), findsNothing);
    expect(find.text('APP'), findsOneWidget);
  });

  testWidgets('erro ao preparar o app: mensagem em vez de tela parada', (tester) async {
    final app = Completer<Widget>();
    await abrir(tester, app.future);
    app.completeError(StateError('banco'));
    await avancar(tester, const Duration(seconds: 4));
    expect(find.textContaining('Não foi possível abrir o Puzzle Band'), findsOneWidget);
  });

  testWidgets('"Remover animacoes": o quadro 99 parado, com fade de entrada, e sai quando o app fica pronto',
      (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await abrir(tester, Future.value(_app));
    expect(lottie(tester).controller!.value, closeTo(AberturaDoApp.progressoFinal, 1e-9), reason: 'sem tocar');
    final entrada = tester.widget<FadeTransition>(
        find.ancestor(of: find.byType(Lottie), matching: find.byType(FadeTransition)).first);
    expect(entrada.opacity.value, 0);

    await avancar(tester, const Duration(milliseconds: 260));
    expect(lottie(tester).controller!.value, closeTo(AberturaDoApp.progressoFinal, 1e-9), reason: 'continua parado');
    expect(entrada.opacity.value, 1);
    await avancar(tester, const Duration(milliseconds: 300));
    expect(find.byType(TelaDeAbertura), findsNothing);
  });

  testWidgets('aberto por uma notificacao de alerta: sem animacao, direto para o app', (tester) async {
    final app = Completer<Widget>();
    await abrir(tester, app.future, pular: true);
    expect(find.byType(Lottie), findsNothing);
    app.complete(_app);
    await tester.pump();
    await tester.pump();
    expect(find.byType(TelaDeAbertura), findsNothing, reason: 'sem fade');
    expect(find.text('APP'), findsOneWidget);
  });

  testWidgets('o fundo segue o tema do sistema: #F0F3F5 no claro e #11181D no escuro', (tester) async {
    await abrir(tester, Completer<Widget>().future);
    expect(fundo(tester), const Color(0xFFF0F3F5));
    expect(fundo(tester), CoresApp.claro.fundo);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pump();
    expect(fundo(tester), const Color(0xFF11181D));
    expect(fundo(tester), CoresApp.escuro.fundo);
    await avancar(tester, const Duration(seconds: 4));
  });

  testWidgets('icone completo com o encaixe amarelo antes da entrada das letras', (tester) async {
    await abrir(tester, Completer<Widget>().future);
    await avancar(tester, const Duration(milliseconds: 500));
    await expectLater(find.byType(AberturaDoApp), matchesGoldenFile('goldens/abertura_icone_completo.png'));
    await avancar(tester, const Duration(seconds: 3));
  });

  for (final tamanho in const [Size(360, 640), Size(390, 844), Size(430, 932)]) {
    final nome = '${tamanho.width.toInt()}x${tamanho.height.toInt()}';
    testWidgets('$nome: a animacao centralizada, no tamanho da regra, em todos os quadros', (tester) async {
      await abrir(tester, Completer<Widget>().future, tamanho: tamanho);
      final esperado = TelaDeAbertura.tamanhoDaAnimacao(tamanho.width);
      for (var quadro = 0; quadro <= 99; quadro += 11) {
        await tester.pump();
        final r = tester.getRect(find.byType(Lottie));
        expect(r.size.width, closeTo(esperado.width, 0.01));
        expect(r.size.height, closeTo(esperado.height, 0.01));
        expect(r.center.dx, closeTo(tamanho.width / 2, 0.01), reason: 'quadro $quadro');
        expect(r.center.dy, closeTo(tamanho.height / 2, 0.01), reason: 'quadro $quadro');
        await avancar(tester, const Duration(milliseconds: 183));
      }
      await expectLater(find.byType(AberturaDoApp), matchesGoldenFile('goldens/abertura_$nome.png'));
      await avancar(tester, const Duration(seconds: 2));
    });
  }

  testWidgets('tema escuro: imagem do quadro final', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await abrir(tester, Completer<Widget>().future);
    await avancar(tester, const Duration(milliseconds: 1700));
    await expectLater(find.byType(AberturaDoApp), matchesGoldenFile('goldens/abertura_escuro_390x844.png'));
    await avancar(tester, const Duration(seconds: 2));
  });

  group('primeira tela depois da abertura', () {
    Future<void> abrirOApp(WidgetTester tester, {required bool concluida}) async {
      final servico = await calmo();
      final c = await configuracaoDe(
        servico.prefs,
        SistemaFalso(notificacoes: true, bateria: true, servico: true),
        concluida: concluida,
      );
      await servico.historicoLocal.ocioso;
      final app = AppScope(
        service: servico,
        child: PreferenciasScope(
          preferencias: preferenciasDe(servico),
          child: ConfiguracaoScope(configuracao: c, child: const PuzzleBandApp()),
        ),
      );
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await abrir(tester, Future.value(app));
      await avancar(tester, const Duration(milliseconds: 900));
      await carregarImagens(tester);
      await tester.pumpAndSettle();
      expect(find.byType(TelaDeAbertura), findsNothing);
    }

    testWidgets('primeira abertura: "Configurar alertas"', (tester) async {
      await abrirOApp(tester, concluida: false);
      expect(find.text('Configurar alertas'), findsOneWidget);
      expect(find.byType(MainNavigation), findsNothing);
    });

    testWidgets('outras aberturas: o Inicio', (tester) async {
      await abrirOApp(tester, concluida: true);
      expect(find.text('Configurar alertas'), findsNothing);
      expect(find.byType(MainNavigation), findsOneWidget);
    });
  });
}
