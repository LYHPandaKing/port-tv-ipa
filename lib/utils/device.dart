import 'dart:io';

import 'package:flutter/material.dart';

Future<bool> isLowResolution() async {
  if (Platform.isMacOS) {
    return false;
  }
  final screenInfo = await getScreenInfo();
  return screenInfo['height']! / screenInfo['ratio']! < 900;
}

Future<Map<String, double>> getScreenInfo() async {
  final mediaQuery = MediaQueryData.fromView(
    WidgetsBinding.instance.platformDispatcher.views.first,
  );
  final screenSize =
      WidgetsBinding.instance.platformDispatcher.displays.first.size;
  return {
    'width': screenSize.width,
    'height': screenSize.height,
    'ratio': mediaQuery.devicePixelRatio,
  };
}

bool isDesktop() {
  return Platform.isWindows || Platform.isMacOS || Platform.isLinux;
}

/// True on Apple TV. flutter-tvos reports `Platform.isIOS == true` on
/// tvOS as well, so iPhone/iPad-only behaviour must check this too.
/// `operatingSystem` is used instead of `Platform.isTvOS` so the code
/// still analyses with a stock Dart SDK.
bool get isTvOS => Platform.operatingSystem == 'tvos';
