import 'dart:async';
import 'dart:io';

import 'package:almomin/core/services/islamic_audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

class _UnusedPlayer extends Fake implements AudioPlayer {
  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a mutation during the scan does not leave the download index empty',
      () async {
    final dir = Directory.systemTemp.createTempSync('downloads-scan-race-');
    File('${dir.path}/adhan_makkah.mp3')
        .writeAsBytesSync(List.filled(2048, 3));
    final gate = Completer<void>();
    final service = IslamicAudioService.forTesting(
      _UnusedPlayer(),
      fileValidator: (track, file) async {
        await gate.future;
        return file.statSync();
      },
    );
    try {
      final scan = service.scanDownloadsForTesting(dir);
      await Future<void>.delayed(Duration.zero);
      // A download finishing or a deletion running now invalidates the scan in
      // flight. The file that is already on disk must stay discoverable.
      await service.deleteAllDownloadedTracks();
      gate.complete();
      await scan;

      expect(service.isDownloaded('adhan_makkah'), isTrue,
          reason: 'the completed scan must not be discarded');
      expect(service.getLocalAudioPath('adhan_makkah'),
          '${dir.path}/adhan_makkah.mp3');
    } finally {
      service.dispose();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  });
}
