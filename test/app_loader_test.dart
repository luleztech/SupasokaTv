import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supasoka/widgets/supasoka_loader.dart';
import 'package:supasoka/widgets/supasoka_spinning_logo.dart';

Widget _app() => MaterialApp(
      home: const Scaffold(body: Center(child: Text('content'))),
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [
          child ?? const SizedBox.shrink(),
          const Positioned.fill(child: AppLoaderOverlay()),
        ],
      ),
    );

void main() {
  testWidgets('shows the splash logo while a reload runs, then hides it', (tester) async {
    await tester.pumpWidget(_app());
    expect(find.byType(SupasokaSpinningLogo), findsNothing);

    var ran = false;
    final done = Completer<void>();
    final future = AppLoader.run(() async {
      ran = true;
      await done.future;
    }, minimum: const Duration(milliseconds: 500));

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(ran, isTrue, reason: 'the refresh must actually run while the loader shows');
    expect(find.byType(SupasokaSpinningLogo), findsOneWidget);
    expect(AppLoader.instance.visible, isTrue);

    done.complete();
    await tester.pump(const Duration(milliseconds: 600));
    await future;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(AppLoader.instance.visible, isFalse);
    expect(find.byType(SupasokaSpinningLogo), findsNothing);
  });

  testWidgets('keeps the loader for the minimum time even if the task is instant', (tester) async {
    await tester.pumpWidget(_app());

    final future = AppLoader.run(
      () async {},
      minimum: const Duration(milliseconds: 800),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(SupasokaSpinningLogo), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 500));
    await future;
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(SupasokaSpinningLogo), findsNothing);
  });

  testWidgets('gives up waiting on a hung task after maxWait', (tester) async {
    await tester.pumpWidget(_app());

    final never = Completer<void>();
    final future = AppLoader.run(
      () => never.future,
      minimum: const Duration(milliseconds: 100),
      maxWait: const Duration(seconds: 2),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await future;
    await tester.pump(const Duration(milliseconds: 500));
    expect(AppLoader.instance.visible, isFalse);
  });

  testWidgets('showAfter: a fast task never flashes the loader', (tester) async {
    await tester.pumpWidget(_app());

    final future = AppLoader.run(
      () async {},
      minimum: Duration.zero,
      showAfter: const Duration(milliseconds: 350),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await future;
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(SupasokaSpinningLogo), findsNothing);
    expect(AppLoader.instance.visible, isFalse);
  });

  testWidgets('showAfter: a slow task reveals the loader, then hides it', (tester) async {
    await tester.pumpWidget(_app());

    final done = Completer<void>();
    final future = AppLoader.run(
      () => done.future,
      minimum: Duration.zero,
      showAfter: const Duration(milliseconds: 350),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(AppLoader.instance.visible, isFalse);

    await tester.pump(const Duration(milliseconds: 400));
    expect(AppLoader.instance.visible, isTrue);
    expect(find.byType(SupasokaSpinningLogo), findsOneWidget);

    done.complete();
    await future;
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(AppLoader.instance.visible, isFalse);
    expect(find.byType(SupasokaSpinningLogo), findsNothing);
  });

  testWidgets('loader is cleared even when the task throws', (tester) async {
    await tester.pumpWidget(_app());

    Object? error;
    final future = AppLoader.run(
      () async => throw StateError('boom'),
      minimum: const Duration(milliseconds: 100),
    ).catchError((Object e) => error = e);
    await tester.pump(const Duration(milliseconds: 200));
    await future;
    await tester.pump(const Duration(milliseconds: 500));

    expect(error, isA<StateError>());
    expect(AppLoader.instance.visible, isFalse);
  });
}
