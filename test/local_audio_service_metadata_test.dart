import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_like/data/local_audio_service.dart';

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory =
        await Directory.systemTemp.createTemp('music_like_metadata');
  });

  tearDown(() async {
    await tempDirectory.delete(recursive: true);
  });

  test('reads M4A metadata when the moov atom is after a large mdat atom',
      () async {
    List<int> atom(List<int> type, List<int> body) {
      final size = body.length + 8;
      return [
        (size >> 24) & 0xff,
        (size >> 16) & 0xff,
        (size >> 8) & 0xff,
        size & 0xff,
        ...type,
        ...body,
      ];
    }

    final dataAtom = atom(
      'data'.codeUnits,
      [0, 0, 0, 1, 0, 0, 0, 0, ...utf8.encode('Embedded title')],
    );
    final titleAtom = atom([0xa9, 0x6e, 0x61, 0x6d], dataAtom);
    final artistAtom = atom(
        [0xa9, 0x41, 0x52, 0x54],
        atom(
          'data'.codeUnits,
          [0, 0, 0, 1, 0, 0, 0, 0, ...utf8.encode('Embedded artist')],
        ));
    final albumAtom = atom(
        [0xa9, 0x61, 0x6c, 0x62],
        atom(
          'data'.codeUnits,
          [0, 0, 0, 1, 0, 0, 0, 0, ...utf8.encode('Embedded album')],
        ));
    final ilst = atom('ilst'.codeUnits, [
      ...titleAtom,
      ...artistAtom,
      ...albumAtom,
    ]);
    final meta = atom('meta'.codeUnits, [0, 0, 0, 0, ...ilst]);
    final udta = atom('udta'.codeUnits, meta);
    final moov = atom('moov'.codeUnits, udta);
    final largeMdat = atom('mdat'.codeUnits, List<int>.filled(700 * 1024, 0));
    final file = File('${tempDirectory.path}/sample.m4a');
    await file.writeAsBytes([
      ...atom('ftyp'.codeUnits, 'M4A '.codeUnits),
      ...largeMdat,
      ...moov,
    ]);

    final metadata =
        await LocalAudioServiceImpl().parseMetadataBatch([file.path]);

    expect(metadata, hasLength(1));
    expect(metadata.single.title, 'Embedded title');
    expect(metadata.single.artist, 'Embedded artist');
    expect(metadata.single.album, 'Embedded album');
  });
}
