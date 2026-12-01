import 'package:flutter_ai_communications_android/flutter_ai_communications_android.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Android adapter registers and names itself android', () {
    FlutterAiCommunicationsPlatform.debugReset();
    FlutterAiCommunicationsAndroid.registerWith();
    expect(
      FlutterAiCommunicationsPlatform.instance,
      isA<FlutterAiCommunicationsAndroid>(),
    );
    expect(FlutterAiCommunicationsPlatform.instance.platformName, 'android');
    FlutterAiCommunicationsPlatform.debugReset();
  });

  // The mock events channel pushes whatever the test sends, so this proves the
  // Dart side only. The Kotlin plugin reports a default-device change as a
  // route event, not a catalog push (#139); that runs on a device only.
  endpointCatalogContract('FlutterAiCommunicationsAndroid over the channels', (
    initial,
  ) async {
    late FlutterAiCommunicationsAndroid adapter;
    return MethodChannelEndpointCatalogHarness(
      initial,
      create: () => adapter = FlutterAiCommunicationsAndroid(),
      disposePlatform: () => adapter.dispose(),
    );
  });
}
