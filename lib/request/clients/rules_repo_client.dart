import 'package:dio/dio.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/ech_adapter.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/network/rules_mirror.dart';

class RulesRepoClient {
  RulesRepoClient._();

  static final RulesRepoClient instance = RulesRepoClient._();

  Future<String> getText(String url, {CancelToken? cancelToken}) async {
    final preferred = url.startsWith(ApiEndpoints.pluginShop)
        ? RulesMirror.current
        : RulesMirror.direct;
    // A dead mirror must not make the whole rules repository
    // unreachable: try the preferred route, then the others.
    final mirrors = <RulesMirror>[
      preferred,
      RulesMirror.direct,
      RulesMirror.ghfast,
      RulesMirror.ghProxy,
      RulesMirror.gitcode,
    ].toSet().toList();
    DioException? lastError;
    for (final mirror in mirrors) {
      try {
        final response = await DioFactory.rulesRepoDio.get<String>(
          switch (mirror) {
            RulesMirror.direct => url,
            RulesMirror.ghProxy => ApiEndpoints.ghProxyMirror + url,
            RulesMirror.ghfast => ApiEndpoints.ghfastMirror + url,
            RulesMirror.gitcode => url.startsWith(ApiEndpoints.pluginShop)
                ? ApiEndpoints.gitcodeMirror +
                    url.substring(ApiEndpoints.pluginShop.length)
                : url,
          },
          options: Options(
            responseType: ResponseType.plain,
            extra: mirror == RulesMirror.ghProxy ? echExtra : null,
          ),
          cancelToken: cancelToken,
        );
        return response.data ?? '';
      } on DioException catch (e) {
        lastError = e;
        if (CancelToken.isCancel(e)) break;
      }
    }
    throw await NetworkErrorMapper.mapException(lastError!);
  }
}
