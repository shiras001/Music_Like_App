import 'package:flutter_test/flutter_test.dart';
import 'package:music_like/domain/entities.dart';

void main() {
  Song createSong({required String fileFormat, String? localPath}) => Song(
        id: 'song',
        title: 'title',
        artist: 'artist',
        album: 'album',
        duration: Duration.zero,
        fileFormat: fileFormat,
        localPath: localPath,
      );

  test('recognizes MP4 using either its format or local file extension', () {
    expect(createSong(fileFormat: 'MP4').isVideo, isTrue);
    expect(
      createSong(fileFormat: 'unknown', localPath: '/music/clip.MP4').isVideo,
      isTrue,
    );
  });

  test('does not classify audio formats as video', () {
    expect(
      createSong(fileFormat: 'M4A', localPath: '/music/song.m4a').isVideo,
      isFalse,
    );
  });
}
