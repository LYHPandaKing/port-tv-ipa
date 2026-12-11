import 'dart:io';

import 'package:kazumi/utils/device.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:path_provider_tvos/path_provider_tvos.dart';

/// tvOS sandbox reality (measured on real hardware by
/// path_provider_tvos): only Library/Caches and tmp are writable.
/// Application Support cannot even be created and Documents denies
/// writes, so Kazumi's Hive/settings/plugins storage must live under
/// Caches on Apple TV. It is purgeable by the system, which is the
/// platform contract for local data on tvOS.
void registerTvosPathProvider() {
  if (!isTvOS) return;
  PathProviderPlatform.instance = _TvosCachePathProvider();
}

base class _TvosCachePathProvider extends PathProviderTvos {
  Future<String?> _cacheSubdir(String name) async {
    final cache = await getApplicationCachePath();
    if (cache == null) return null;
    final dir = Directory(p.join(cache, name));
    await dir.create(recursive: true);
    return dir.path;
  }

  @override
  Future<String?> getApplicationSupportPath() => _cacheSubdir('support');

  @override
  Future<String?> getApplicationDocumentsPath() => _cacheSubdir('documents');

  @override
  Future<String?> getDownloadsPath() => _cacheSubdir('downloads');
}
