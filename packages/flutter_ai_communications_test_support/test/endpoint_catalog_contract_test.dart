import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';

void main() {
  endpointCatalogContract('FakeCommunicationsPlatform', (initial) async {
    return FakeEndpointCatalogHarness(initial);
  });

  endpointCatalogContract('MethodChannelCommunicationsPlatform', (
    initial,
  ) async {
    late MethodChannelCommunicationsPlatform adapter;
    return MethodChannelEndpointCatalogHarness(
      initial,
      create: () =>
          adapter = MethodChannelCommunicationsPlatform(platformName: 'test'),
      disposePlatform: () => adapter.dispose(),
    );
  });
}
