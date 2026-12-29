import 'dart:io';import 'dart:convert';import 'dart:ui' as ui;
import 'package:flutter/material.dart';import 'package:flutter/rendering.dart';import 'package:flutter/services.dart';import 'package:flutter_test/flutter_test.dart';import 'package:shared_preferences/shared_preferences.dart';
import 'package:almomin/core/services/settings_service.dart';import 'package:almomin/core/services/quran_repository.dart';import 'package:almomin/features/mushaf/widgets/tafsir_viewer_sheet.dart';import 'package:almomin/features/mushaf/screens/quran_asbab_nuzul_screen.dart';
import 'support/material_icons_font.dart';
void main(){if(!Directory('/tmp/offline-corpus-preparation').existsSync()){test('offline review corpus present',(){},skip:'the offline review corpus is not on this machine (/tmp/offline-corpus-preparation); these are private review tests, not part of the shipped data');return;}
 testWidgets('isolated activated readers show real source and shared-context labels at320and480',(t)async{
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler('flutter/assets',(m)async{final f=File(utf8.decode(m!.buffer.asUint8List()));return f.existsSync()?ByteData.sublistView(f.readAsBytesSync()):null;});
  SharedPreferences.setMockInitialValues({'default_tafsir_edition':'saadi'});
  await t.runAsync(()async{await SettingsService.instance.init(forceReload:true);for(final item in {'Amiri':'assets/fonts/Amiri-Regular.ttf','MaterialIcons':materialIconsFontPath()}.entries){await(FontLoader(item.key)..addFont(Future.value(ByteData.sublistView(File(item.value).readAsBytesSync())))).load();}});
  t.view.devicePixelRatio=1;addTearDown(t.view.resetPhysicalSize);addTearDown(t.view.resetDevicePixelRatio);
  for(final spec in [<dynamic>['lubab',4,110,320],<dynamic>['lubab',21,1,320],<dynamic>['lubab',53,19,320],<dynamic>['lubab',56,13,320],<dynamic>['lubab',108,1,320]]){
   t.view.physicalSize=Size((spec[3]as int).toDouble(),1100);final key=GlobalKey();late Widget child;
   if(spec[0]=='saadi'){
    late dynamic s,a;await t.runAsync(()async{s=await QuranRepository.getSurah(spec[1]);a=await QuranRepository.getAyah(spec[1],spec[2]);});child=TafsirViewerSheet(surah:s,initialAyah:a);
   }else{child=QuranAsbabNuzulScreen(initialSurahId:spec[1],initialAyah:spec[2]);}
   await t.pumpWidget(RepaintBoundary(key:key,child:MaterialApp(debugShowCheckedModeBanner:false,theme:ThemeData(fontFamily:'Amiri'),home:Scaffold(body:Directionality(textDirection:TextDirection.rtl,child:child)))));
   await t.runAsync(()async{for(var i=0;i<100;i++){await Future<void>.delayed(const Duration(milliseconds:15));await t.pump();}});await t.pumpAndSettle();
   expect(t.takeException(),isNull);expect(find.textContaining('لم يُربط'),findsNothing);expect(find.textContaining('تعذر قراءة'),findsNothing);
   if(spec[0]=='saadi'&&spec[1]==2){final label=find.textContaining('ملحق اختلاف النسختين').first;expect(label,findsOneWidget);await t.ensureVisible(label);}
   if(spec[0]=='lubab'){
    final phrase=spec[1]==4?'رواية من سياق البقرة 108':spec[1]==21?'رواية من سياق هود 8':spec[1]==56?'طريقان يبدآن بذكر الواقعة':spec[1]==108?'رواية من سياق القدر':'رواية من سياق الإسراء 73';final note=find.textContaining(phrase);expect(note,findsOneWidget);await t.ensureVisible(note);
   }
   await t.pumpAndSettle();expect(t.takeException(),isNull);
   await t.runAsync(()async{final image=await(key.currentContext!.findRenderObject()as RenderRepaintBoundary).toImage();final bytes=await image.toByteData(format:ui.ImageByteFormat.png);File('/tmp/offline-corpus-preparation/pagepass-${spec[0]}-${spec[1]}-${spec[2]}-${spec[3]}.png').writeAsBytesSync(bytes!.buffer.asUint8List());});
  }
 });
}
