import 'dart:io';

import 'package:almomin/core/services/settings_service.dart';
import 'package:almomin/core/services/stories_service.dart';
import 'package:almomin/features/stories/story_detail_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('story detail loads the download index without another screen',
      (tester) async {
    final temp = Directory.systemTemp.createTempSync('story-index-');
    final dir = Directory('${temp.path}/prophet_stories')..createSync();
    final story = StoriesService.instance.getAllStories().first;
    File('${dir.path}/${story.id}.mp3').writeAsBytesSync(List.filled(2048, 4));

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => temp.path,
    );
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.init(forceReload: true);

    // The story is on the device, but nothing has loaded the index yet.
    expect(StoriesService.instance.isDownloaded(story.id), isFalse);

    // Opening the screen is what loads the index, and that read touches the
    // real filesystem, so it has to run where real async work can finish.
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(home: StoryDetailScreen(story: story)));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();

    expect(StoriesService.instance.isDownloaded(story.id), isTrue,
        reason: 'the detail screen must load the download index itself');
    expect(StoriesService.instance.getLocalAudioPath(story.id),
        '${dir.path}/${story.id}.mp3');

    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });
}
