/// データ層：リポジトリパターンの実装
/// - 設定データモデル（AppSettings, LyricsSettings, YouTubeSettings）
/// - リポジトリインターフェース（IMusicRepository, IPlaylistRepository, ILocalSettingsRepository）
/// - 実装クラス
///
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import '../domain/entities.dart';
import 'local_audio_service.dart';
import 'local_music_db.dart';
import 'thumbnail_store.dart';

/// 編集画面のメタデータをローカル音声ファイルへ書き込む。
class LocalMetadataWriter {
  static Future<void> write(String filePath, Map<String, dynamic> data) async {
    final file = File(filePath);
    if (!await file.exists()) return;
    final ext = p.extension(filePath).toLowerCase();
    if (ext == '.mp3') {
      await _writeId3(file, data);
    } else if (ext == '.m4a' || ext == '.mp4') {
      await _writeMp4(file, data);
    }
  }

  static Future<void> _writeId3(File file, Map<String, dynamic> data) async {
    final original = await file.readAsBytes();
    var body = original;
    if (body.length >= 10 &&
        body[0] == 0x49 &&
        body[1] == 0x44 &&
        body[2] == 0x33) {
      final tagSize = ((body[6] & 0x7f) << 21) |
          ((body[7] & 0x7f) << 14) |
          ((body[8] & 0x7f) << 7) |
          (body[9] & 0x7f);
      body = body.sublist(10 + tagSize);
    }

    final frames = <List<int>>[];
    void addFrame(String id, String? value) {
      if (value == null) return;
      final text = utf8.encode(value);
      final payload = <int>[3, ...text];
      frames.add([
        ...ascii.encode(id),
        ..._uint32(payload.length),
        0,
        0,
        ...payload,
      ]);
    }

    addFrame('TIT2', data['title'] as String?);
    addFrame('TPE1', data['artist'] as String?);
    addFrame('TALB', data['album'] as String?);
    addFrame('TSOT', data['titleReading'] as String?);
    addFrame('TSOP', data['artistReading'] as String?);
    addFrame('TSOA', data['albumReading'] as String?);
    if (frames.isEmpty) return;

    final frameBytes = frames.expand((frame) => frame).toList();
    final tagSize = frameBytes.length;
    final header = <int>[
      0x49,
      0x44,
      0x33,
      4,
      0,
      0,
      (tagSize >> 21) & 0x7f,
      (tagSize >> 14) & 0x7f,
      (tagSize >> 7) & 0x7f,
      tagSize & 0x7f,
    ];
    await file.writeAsBytes(<int>[...header, ...frameBytes, ...body]);
  }

  static Future<void> _writeMp4(File file, Map<String, dynamic> data) async {
    List<int> bytes = await file.readAsBytes();
    final tags = <String, String?>{
      '\u00a9nam': data['title'] as String?,
      '\u00a9ART': data['artist'] as String?,
      '\u00a9alb': data['album'] as String?,
      'sonm': data['titleReading'] as String?,
      'soar': data['artistReading'] as String?,
      'soal': data['albumReading'] as String?,
    };
    for (final entry in tags.entries) {
      if (entry.value != null) {
        bytes = _replaceMp4TextAtom(
          bytes,
          entry.key,
          entry.value!,
        );
      }
    }
    await file.writeAsBytes(bytes);
  }

  static List<int> _replaceMp4TextAtom(
    List<int> bytes,
    String tag,
    String value,
  ) {
    final tagBytes = utf8.encode(tag);
    final textBytes = utf8.encode(value);
    final payload = <int>[
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
      ...textBytes,
    ];

    List<int> rewrite(List<int> input) {
      final output = <int>[];
      var offset = 0;
      while (offset + 8 <= input.length) {
        var size = _readUint32(input, offset);
        if (size == 1 && offset + 16 <= input.length) {
          size = _readUint64(input, offset + 8);
          offset += 8;
        }
        if (size < 8 || offset + size > input.length) {
          output.addAll(input.sublist(offset));
          break;
        }
        final name = input.sublist(offset + 4, offset + 8);
        var body = input.sublist(offset + 8, offset + size);
        if (_bytesEqual(name, tagBytes) && tagBytes.length == 4) {
          final dataAtom = <int>[
            ..._uint32(8 + payload.length),
            ...ascii.encode('data'),
            ...payload,
          ];
          body = dataAtom;
        } else {
          body = rewrite(body);
        }
        final newSize = 8 + body.length;
        output.addAll(_uint32(newSize));
        output.addAll(name);
        output.addAll(body);
        offset += size;
      }
      if (offset < input.length) output.addAll(input.sublist(offset));
      return output;
    }

    return rewrite(bytes);
  }

  static int _readUint32(List<int> bytes, int offset) {
    return (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
  }

  static int _readUint64(List<int> bytes, int offset) =>
      throw UnsupportedError('MP4 64-bit size is not supported');

  static List<int> _uint32(int value) => <int>[
        (value >> 24) & 0xff,
        (value >> 16) & 0xff,
        (value >> 8) & 0xff,
        value & 0xff,
      ];

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

// ============================================================================
// 設定データモデル
// ============================================================================

/// YouTube音声抽出設定
class YouTubeSettings {
  final bool enabled; // YouTube機能の有効/無効
  final String outputFormat; // M4A / MP3 / FLAC
  final int bitrate; // ビットレート（kbps）
  final int samplingRate; // サンプリングレート（Hz）

  YouTubeSettings({
    this.enabled = false,
    this.outputFormat = 'M4A',
    this.bitrate = 256,
    this.samplingRate = 44100,
  });

  YouTubeSettings copyWith({
    bool? enabled,
    String? outputFormat,
    int? bitrate,
    int? samplingRate,
  }) {
    return YouTubeSettings(
      enabled: enabled ?? this.enabled,
      outputFormat: outputFormat ?? this.outputFormat,
      bitrate: bitrate ?? this.bitrate,
      samplingRate: samplingRate ?? this.samplingRate,
    );
  }
}

/// ローカルファイル読込設定
class LocalFileSettings {
  final bool autoScanEnabled; // フォルダ自動スキャン有効
  final List<String> scanPaths; // スキャン対象フォルダ
  final bool duplicateDetection; // 重複検出ポリシー（古い方を削除）

  LocalFileSettings({
    this.autoScanEnabled = false,
    this.scanPaths = const [],
    this.duplicateDetection = false,
  });

  LocalFileSettings copyWith({
    bool? autoScanEnabled,
    List<String>? scanPaths,
    bool? duplicateDetection,
  }) {
    return LocalFileSettings(
      autoScanEnabled: autoScanEnabled ?? this.autoScanEnabled,
      scanPaths: scanPaths ?? this.scanPaths,
      duplicateDetection: duplicateDetection ?? this.duplicateDetection,
    );
  }
}

/// 歌詞表示設定
class LyricsSettings {
  final int contextLines; // 前後の表示行数
  final double fontSize; // フォントサイズ
  final bool showBackground; // 背景にサムネイルを表示するか

  LyricsSettings({
    this.contextLines = 2,
    this.fontSize = 16.0,
    this.showBackground = true,
  });

  LyricsSettings copyWith({
    int? contextLines,
    double? fontSize,
    bool? showBackground,
  }) {
    return LyricsSettings(
      contextLines: contextLines ?? this.contextLines,
      fontSize: fontSize ?? this.fontSize,
      showBackground: showBackground ?? this.showBackground,
    );
  }
}

/// アプリケーション全体設定
class AppSettings {
  final YouTubeSettings youtubeSettings;
  final LocalFileSettings localFileSettings;
  final LyricsSettings lyricsSettings;
  final bool airPlayEnabled; // AirPlay選択機能
  final String locale; // アプリの表示言語（'ja','en','zh'）
  final int themeBackgroundColor; // 背景色（ARGB）
  final int themeTextColor; // 文字色（ARGB）
  final String? backgroundImagePath; // 背景画像パス
  final double backgroundImageScale; // 背景画像拡大率
  final double backgroundImageOffsetX; // 背景画像Xオフセット（-1.0〜1.0）
  final double backgroundImageOffsetY; // 背景画像Yオフセット（-1.0〜1.0）
  final double backgroundImageOpacity; // 背景画像透明率（0.0〜1.0）
  final double backgroundImageBlurSigma; // 背景画像ぼかし（0.0〜20.0）
  final double backgroundImageBrightness; // 背景画像明度（0.5〜1.5）
  final bool silenceSkipEnabled; // 無音スキップ有効/無効
  final int silenceSkipThreshold; // 無音判定の閾値（ミリ秒）
  // 歌詞背景の表示は `lyricsSettings.showBackground` に統合

  AppSettings({
    YouTubeSettings? youtubeSettings,
    LocalFileSettings? localFileSettings,
    LyricsSettings? lyricsSettings,
    this.airPlayEnabled = true,
    this.locale = 'ja',
    this.themeBackgroundColor = 0xFF000000,
    this.themeTextColor = 0xFFFFFFFF,
    this.backgroundImagePath,
    this.backgroundImageScale = 1.0,
    this.backgroundImageOffsetX = 0.0,
    this.backgroundImageOffsetY = 0.0,
    this.backgroundImageOpacity = 1.0,
    this.backgroundImageBlurSigma = 0.0,
    this.backgroundImageBrightness = 1.0,
    this.silenceSkipEnabled = false,
    this.silenceSkipThreshold = 500,
    // ライリクス設定は既に初期化される
  })  : youtubeSettings = youtubeSettings ?? YouTubeSettings(),
        localFileSettings = localFileSettings ?? LocalFileSettings(),
        lyricsSettings = lyricsSettings ?? LyricsSettings();

  AppSettings copyWith({
    YouTubeSettings? youtubeSettings,
    LocalFileSettings? localFileSettings,
    LyricsSettings? lyricsSettings,
    bool? airPlayEnabled,
    String? locale,
    int? themeBackgroundColor,
    int? themeTextColor,
    String? backgroundImagePath,
    double? backgroundImageScale,
    double? backgroundImageOffsetX,
    double? backgroundImageOffsetY,
    double? backgroundImageOpacity,
    double? backgroundImageBlurSigma,
    double? backgroundImageBrightness,
    bool? silenceSkipEnabled,
    int? silenceSkipThreshold,
    // lyrics background options moved into LyricsSettings
  }) {
    return AppSettings(
      youtubeSettings: youtubeSettings ?? this.youtubeSettings,
      localFileSettings: localFileSettings ?? this.localFileSettings,
      lyricsSettings: lyricsSettings ?? this.lyricsSettings,
      airPlayEnabled: airPlayEnabled ?? this.airPlayEnabled,
      locale: locale ?? this.locale,
      themeBackgroundColor: themeBackgroundColor ?? this.themeBackgroundColor,
      themeTextColor: themeTextColor ?? this.themeTextColor,
      backgroundImagePath: backgroundImagePath ?? this.backgroundImagePath,
      backgroundImageScale: backgroundImageScale ?? this.backgroundImageScale,
      backgroundImageOffsetX:
          backgroundImageOffsetX ?? this.backgroundImageOffsetX,
      backgroundImageOffsetY:
          backgroundImageOffsetY ?? this.backgroundImageOffsetY,
      backgroundImageOpacity:
          backgroundImageOpacity ?? this.backgroundImageOpacity,
      backgroundImageBlurSigma:
          backgroundImageBlurSigma ?? this.backgroundImageBlurSigma,
      backgroundImageBrightness:
          backgroundImageBrightness ?? this.backgroundImageBrightness,
      silenceSkipEnabled: silenceSkipEnabled ?? this.silenceSkipEnabled,
      silenceSkipThreshold: silenceSkipThreshold ?? this.silenceSkipThreshold,
      // lyricsSettings handled separately
    );
  }
}

// ============================================================================
// リポジトリインターフェース
// ============================================================================

/// 楽曲操作リポジトリ
abstract class IMusicRepository {
  Future<List<Song>> fetchLibrary();
  Future<Song?> getSongById(String id);
  Future<void> updateSongMetadata(String songId, Map<String, dynamic> data);
  Future<void> updateSongVolumeOffset(String songId, double offsetDb);
  Future<void> deleteSong(String songId);
  Future<void> upsertSong(Song song, {int parseState = 1});
  Future<void> upsertSongs(List<Song> songs, {int parseState = 1});
  Future<Set<String>> getExistingLocalPaths(List<String> paths);
  Future<void> clearLibrary();
  Future<List<String>> getUnparsedFilePaths({int limit = 100});
}

/// プレイリスト操作リポジトリ
abstract class IPlaylistRepository {
  Future<List<Playlist>> fetchAllPlaylists();
  Future<Playlist?> getPlaylistById(String id);
  Future<String> createPlaylist(String name, {String? description});
  Future<void> updatePlaylistName(String playlistId, String newName);
  Future<void> addSongToPlaylist(String playlistId, String songId);
  Future<void> removeSongFromPlaylist(String playlistId, String songId);
  Future<void> reorderPlaylist(String playlistId, int fromIndex, int toIndex);
  Future<void> deletePlaylist(String playlistId);
}

/// アーティスト操作リポジトリ
abstract class IArtistRepository {
  Future<List<Artist>> fetchAllArtists();
  Future<Artist?> getArtistById(String id);
  Future<List<Song>> getSongsByArtist(String artistId);
}

/// アルバム操作リポジトリ
abstract class IAlbumRepository {
  Future<List<Album>> fetchAllAlbums();
  Future<Album?> getAlbumById(String id);
  Future<List<Song>> getSongsByAlbum(String albumId);
}

/// 設定保存リポジトリ
abstract class ILocalSettingsRepository {
  Future<AppSettings> getSettings();
  Future<void> saveSettings(AppSettings settings);
}

/// 検索リポジトリ
abstract class ISearchRepository {
  Future<List<Song>> searchSongs(String query);
  Future<List<Artist>> searchArtists(String query);
  Future<List<Album>> searchAlbums(String query);
  Future<List<Playlist>> searchPlaylists(String query);
}

// ============================================================================
// リポジトリ実装クラス
// ============================================================================

class MusicRepositoryImpl implements IMusicRepository {
  Future<File> _getMetadataOverridesFile() async {
    final appDocDir = await getApplicationDocumentsDirectory();
    return File(p.join(appDocDir.path, 'metadata_overrides.json'));
  }

  Future<Map<String, dynamic>> _readMetadataOverrides() async {
    try {
      final file = await _getMetadataOverridesFile();
      if (!await file.exists()) return {};
      final content = await file.readAsString();
      if (content.trim().isEmpty) return {};
      final decoded = jsonDecode(content);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return {};
  }

  Future<void> _writeMetadataOverrides(Map<String, dynamic> data) async {
    final file = await _getMetadataOverridesFile();
    await file.writeAsString(jsonEncode(data));
  }

  @override
  Future<List<Song>> fetchLibrary() async {
    try {
      final metadataOverrides = await _readMetadataOverrides();

      // アプリ専用ディレクトリの Music フォルダをスキャン
      final appDocDir = Directory(
        (await getApplicationDocumentsDirectory()).path,
      );
      final musicDir = Directory('${appDocDir.path}/Music');

      if (!await musicDir.exists()) {
        // ディレクトリがまだ作成されていない場合は空リストを返す
        return [];
      }

      final songs = <Song>[];
      int songCounter = 0;

      try {
        // Music ディレクトリ内の音声ファイルを列挙
        final localService = LocalAudioServiceImpl();
        await for (final entity in musicDir.list()) {
          if (entity is File) {
            final fileName = entity.path.split('/').last;
            final extension = fileName.split('.').last.toLowerCase();

            // サポートされているフォーマットか確認
            if (['mp3', 'm4a', 'flac', 'wav', 'aiff'].contains(extension)) {
              songCounter++;
              final fileSize = await entity.length();

              // try to read metadata from file using LocalAudioService
              String title = fileName.replaceAll(RegExp(r'\.[^.]+$'), '');
              String artist = 'Unknown Artist';
              String album = 'Unknown Album';
              Duration duration = Duration.zero;
              String localPath = entity.absolute.path;

              try {
                final meta = await localService.getMetadata(localPath);
                title = meta.title;
                artist = meta.artist;
                album = meta.album;
                duration = meta.duration;

                // 保存されたアートワークがあればファイル化して artworkUrl を設定
                if (meta.artworkData != null && meta.artworkData!.isNotEmpty) {
                  try {
                    final audioDir = p.dirname(localPath);
                    final baseName = p.basenameWithoutExtension(localPath);
                    final artPath = p.join(audioDir, '${baseName}_cover.jpg');
                    final artFile = File(artPath);
                    if (!artFile.existsSync()) {
                      await artFile.writeAsBytes(meta.artworkData!);
                    }
                    // set artworkUrl to local file path
                    // store as file:// URI so Image.file / Image.network can use it if needed
                    // but UI currently uses Image.network; using file path should still work with Image.file elsewhere
                    // we store the absolute path
                    // assign later when constructing Song
                    // temporarily attach to a variable
                    // we'll set artworkUrl below

                    // Use a small variable to keep path
                    // (will be assigned to song.artworkUrl)

                    // assign to local variable for later
                    // (we'll reuse 'title' etc.)

                    // store artPath to local variable by shadowing

                    // Save artPath in a map or closure-free var

                    // For simplicity, temporarily set album to itself
                  } catch (e) {
                    // ignore artwork write errors
                  }
                }
              } catch (e) {
                // フォールバック: サイズから推定
                if (extension == 'flac') {
                  duration =
                      Duration(seconds: (fileSize ~/ 40000).clamp(1, 86400));
                } else {
                  duration =
                      Duration(seconds: (fileSize ~/ 16000).clamp(1, 86400));
                }
              }

              // 一意のIDを生成
              final id = 'local_${songCounter}';

              // determine artwork path (if exists)
              String? artworkPath;
              try {
                final audioDir = p.dirname(localPath);
                final baseName = p.basenameWithoutExtension(localPath);
                final candidate = p.join(audioDir, '${baseName}_cover.jpg');
                if (File(candidate).existsSync()) artworkPath = candidate;
              } catch (_) {}

              // determine lyrics path (if exists)
              String? lyricsPath;
              try {
                final audioDir = p.dirname(localPath);
                final baseName = p.basenameWithoutExtension(localPath);
                final lrcCandidate = p.join(audioDir, '$baseName.lrc');
                final lrcCandidateUpper = p.join(audioDir, '$baseName.LRC');

                if (File(lrcCandidate).existsSync()) {
                  lyricsPath = lrcCandidate;
                  debugPrint('[LRC検出] 小文字: $lrcCandidate');
                } else if (File(lrcCandidateUpper).existsSync()) {
                  lyricsPath = lrcCandidateUpper;
                  debugPrint('[LRC検出] 大文字: $lrcCandidateUpper');
                } else {
                  final dir = Directory(audioDir);
                  if (dir.existsSync()) {
                    // より柔軟な名前マッチング
                    for (final entity in dir.listSync()) {
                      if (entity is File) {
                        final ext = p.extension(entity.path).toLowerCase();
                        final fileName = p.basename(entity.path);
                        final baseNameOfEntity =
                            p.basenameWithoutExtension(fileName);

                        // 拡張子が.lrcで、ベース名が一致
                        if (ext == '.lrc' && baseNameOfEntity == baseName) {
                          lyricsPath = entity.path;
                          debugPrint('[LRC検出] マッチング成功: ${entity.path}');
                          break;
                        }
                        // フォールバック：大文字小文字を無視して比較
                        if (ext == '.lrc' &&
                            baseNameOfEntity.toLowerCase() ==
                                baseName.toLowerCase()) {
                          lyricsPath = entity.path;
                          debugPrint('[LRC検出] 大文字小文字無視マッチング: ${entity.path}');
                          break;
                        }
                      }
                    }
                  }
                }
              } catch (e) {
                debugPrint('[LRC検出エラー] $e');
              }

              // If we found a lyrics file but it's not located in the same
              // directory as the audio file, copy it into the audio directory
              // so the app can always reference a local lyrics file adjacent
              // to the audio file.
              try {
                if (lyricsPath != null) {
                  final audioDir = p.dirname(localPath);
                  final lyricsDir = p.dirname(lyricsPath);
                  if (p.normalize(audioDir) != p.normalize(lyricsDir)) {
                    final destName =
                        p.basename(lyricsPath).toLowerCase().endsWith('.lrc')
                            ? p.basename(lyricsPath)
                            : '${p.basenameWithoutExtension(lyricsPath)}.lrc';
                    var destPath = p.join(audioDir, destName);

                    // If destination already exists, try to avoid overwriting by
                    // appending an index.
                    int idx = 1;
                    while (File(destPath).existsSync()) {
                      final nameOnly = p.basenameWithoutExtension(destName);
                      final ext = p.extension(destName);
                      destPath = p.join(audioDir, '${nameOnly}_$idx$ext');
                      idx++;
                      if (idx > 10) break;
                    }

                    try {
                      await File(lyricsPath).copy(destPath);
                      lyricsPath = destPath;
                      debugPrint('[LRCコピー] $lyricsPath にコピーしました');
                    } catch (e) {
                      debugPrint('[LRCコピー失敗] $e');
                    }
                  }
                }
              } catch (e) {
                debugPrint('[LRCコピー処理エラー] $e');
              }

              var song = Song(
                id: id,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                fileFormat: extension.toUpperCase(),
                isLocal: true,
                localPath: localPath,
                artworkUrl: artworkPath,
                lyricsPath: lyricsPath,
              );

              // メタデータ上書き（ローカルパス単位）
              final override = metadataOverrides[localPath];
              if (override is Map<String, dynamic>) {
                Duration? overrideDuration;
                final durationMs = override['durationMs'];
                if (durationMs is int && durationMs > 0) {
                  overrideDuration = Duration(milliseconds: durationMs);
                }
                song = song.copyWith(
                  title: (override['title'] as String?) ?? song.title,
                  artist: (override['artist'] as String?) ?? song.artist,
                  album: (override['album'] as String?) ?? song.album,
                  artworkUrl:
                      (override['artworkUrl'] as String?) ?? song.artworkUrl,
                  lyricsPath:
                      (override['lyricsPath'] as String?) ?? song.lyricsPath,
                  duration: overrideDuration ?? song.duration,
                );
              }

              // メタデータログ出力
              print('[Library] メタデータ取得:');
              print('  ID: ${song.id}');
              print('  タイトル: ${song.title}');
              print('  アーティスト: ${song.artist}');
              print('  アルバム: ${song.album}');
              print('  フォーマット: ${song.fileFormat}');
              print('  ロスレス: ${song.isLossless}');
              print('  Dolby Atmos: ${song.isDolbyAtmos}');
              print('  ジャケット: ${song.artworkUrl}');
              print('  ローカルパス: ${song.localPath}');
              print('  再生時間: ${song.duration.inSeconds}秒');
              print('  歌詞パス: ${song.lyricsPath}');

              songs.add(song);
            }
          }
        }
      } catch (e) {
        print('[Library] ディレクトリスキャンエラー: $e');
      }

      print('[Library] ライブラリ更新完了: ${songs.length}曲');
      return songs;
    } catch (e) {
      print('[Library] エラー: $e');
      return [];
    }
  }

  @override
  Future<Song?> getSongById(String id) async {
    final library = await fetchLibrary();
    return library.where((s) => s.id == id).firstOrNull;
  }

  @override
  Future<void> updateSongMetadata(
      String songId, Map<String, dynamic> data) async {
    final localPath = data['localPath'] as String?;
    if (localPath == null || localPath.isEmpty) return;
    try {
      await LocalMetadataWriter.write(localPath, data);
    } catch (e) {
      debugPrint('[Metadata] ローカルファイルへの書込みに失敗: $e');
    }

    final overrides = await _readMetadataOverrides();
    final existing = overrides[localPath];
    final normalized = Map<String, dynamic>.from(data);
    final duration = normalized.remove('duration');
    if (duration is Duration) {
      normalized['durationMs'] = duration.inMilliseconds;
    }
    final merged = <String, dynamic>{
      if (existing is Map<String, dynamic>) ...existing,
      for (final entry in normalized.entries)
        if (entry.key != 'localPath') entry.key: entry.value,
    };
    overrides[localPath] = merged;
    await _writeMetadataOverrides(overrides);
  }

  @override
  Future<void> updateSongVolumeOffset(String songId, double offsetDb) async {
    // 楽曲の音量オフセット値を保存
  }

  @override
  Future<void> deleteSong(String songId) async {
    // 楽曲を削除
  }

  @override
  Future<void> upsertSong(Song song, {int parseState = 1}) async {
    await LocalMusicDb.instance.upsertSongs([song], parseState: parseState);
  }

  @override
  Future<void> upsertSongs(List<Song> songs, {int parseState = 1}) async {
    await LocalMusicDb.instance.upsertSongs(songs, parseState: parseState);
  }

  @override
  Future<Set<String>> getExistingLocalPaths(List<String> paths) async {
    return LocalMusicDb.instance.getExistingLocalPaths(paths);
  }

  @override
  Future<void> clearLibrary() async {
    await LocalMusicDb.instance.clearLibrary();
    await ThumbnailStore.clearThumbnails();
  }

  @override
  Future<List<String>> getUnparsedFilePaths({int limit = 100}) async {
    return LocalMusicDb.instance.getUnparsedFilePaths(limit: limit);
  }
}

class MusicDbRepositoryImpl implements IMusicRepository {
  final LocalMusicDb _db = LocalMusicDb.instance;

  @override
  Future<List<Song>> fetchLibrary() async {
    return _db.fetchAllSongs();
  }

  @override
  Future<Song?> getSongById(String id) async {
    return _db.getSongById(id);
  }

  @override
  Future<void> updateSongMetadata(
      String songId, Map<String, dynamic> data) async {
    final localPath = data['localPath'] as String?;
    if (localPath != null && localPath.isNotEmpty) {
      try {
        await LocalMetadataWriter.write(localPath, data);
      } catch (e) {
        debugPrint('[Metadata] ローカルファイルへの書込みに失敗: $e');
      }
    }
    await _db.updateSongMetadata(songId, data);
  }

  @override
  Future<void> updateSongVolumeOffset(String songId, double offsetDb) async {
    // TODO: add volume offset persistence if needed
  }

  @override
  Future<void> deleteSong(String songId) async {
    await _db.deleteSong(songId);
  }

  @override
  Future<void> upsertSong(Song song, {int parseState = 1}) async {
    await _db.upsertSongs([song], parseState: parseState);
  }

  @override
  Future<void> upsertSongs(List<Song> songs, {int parseState = 1}) async {
    await _db.upsertSongs(songs, parseState: parseState);
  }

  @override
  Future<Set<String>> getExistingLocalPaths(List<String> paths) async {
    return _db.getExistingLocalPaths(paths);
  }

  @override
  Future<void> clearLibrary() async {
    await _db.clearLibrary();
    await ThumbnailStore.clearThumbnails();
  }

  @override
  Future<List<String>> getUnparsedFilePaths({int limit = 100}) async {
    return _db.getUnparsedFilePaths(limit: limit);
  }
}

class PlaylistRepositoryImpl implements IPlaylistRepository {
  final Map<String, Playlist> _playlists = {};
  static const String _playlistsKey = 'playlists_v1';
  bool _initialized = false;

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    await _loadFromStorage();
    _initialized = true;
  }

  Future<void> _loadFromStorage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getString(_playlistsKey);
      if (json != null) {
        final data = jsonDecode(json) as Map<String, dynamic>;
        _playlists.clear();
        data.forEach((key, value) {
          try {
            _playlists[key] = Playlist.fromJson(value);
          } catch (e) {
            debugPrint('[PlaylistRepo] Failed to load playlist $key: $e');
          }
        });
      }
    } catch (e) {
      debugPrint('[PlaylistRepo] Failed to load playlists: $e');
    }
  }

  Future<void> _saveToStorage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final data = <String, dynamic>{};
      _playlists.forEach((key, value) {
        data[key] = value.toJson();
      });
      await prefs.setString(_playlistsKey, jsonEncode(data));
    } catch (e) {
      debugPrint('[PlaylistRepo] Failed to save playlists: $e');
    }
  }

  @override
  Future<List<Playlist>> fetchAllPlaylists() async {
    await _ensureInitialized();
    return _playlists.values.toList();
  }

  @override
  Future<Playlist?> getPlaylistById(String id) async {
    await _ensureInitialized();
    return _playlists[id];
  }

  @override
  Future<String> createPlaylist(String name, {String? description}) async {
    await _ensureInitialized();
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    final playlist = Playlist(
      id: id,
      name: name,
      songIds: [],
      description: description,
      createdAt: DateTime.now(),
    );
    _playlists[id] = playlist;
    await _saveToStorage();
    return id;
  }

  @override
  Future<void> updatePlaylistName(String playlistId, String newName) async {
    await _ensureInitialized();
    final playlist = _playlists[playlistId];
    if (playlist != null) {
      _playlists[playlistId] = playlist.copyWith(
        name: newName,
        updatedAt: DateTime.now(),
      );
      await _saveToStorage();
    }
  }

  @override
  Future<void> addSongToPlaylist(String playlistId, String songId) async {
    await _ensureInitialized();
    final playlist = _playlists[playlistId];
    if (playlist != null && !playlist.songIds.contains(songId)) {
      _playlists[playlistId] = playlist.copyWith(
        songIds: [...playlist.songIds, songId],
        updatedAt: DateTime.now(),
      );
      await _saveToStorage();
    }
  }

  @override
  Future<void> removeSongFromPlaylist(String playlistId, String songId) async {
    await _ensureInitialized();
    final playlist = _playlists[playlistId];
    if (playlist != null) {
      _playlists[playlistId] = playlist.copyWith(
        songIds: playlist.songIds.where((id) => id != songId).toList(),
        updatedAt: DateTime.now(),
      );
      await _saveToStorage();
    }
  }

  @override
  Future<void> reorderPlaylist(
      String playlistId, int fromIndex, int toIndex) async {
    await _ensureInitialized();
    final playlist = _playlists[playlistId];
    if (playlist != null) {
      final songIds = List<String>.from(playlist.songIds);
      final item = songIds.removeAt(fromIndex);
      songIds.insert(toIndex, item);
      _playlists[playlistId] = playlist.copyWith(
        songIds: songIds,
        updatedAt: DateTime.now(),
      );
      await _saveToStorage();
    }
  }

  @override
  Future<void> deletePlaylist(String playlistId) async {
    await _ensureInitialized();
    _playlists.remove(playlistId);
    await _saveToStorage();
  }
}

class ArtistRepositoryImpl implements IArtistRepository {
  @override
  Future<List<Artist>> fetchAllArtists() async {
    await Future.delayed(const Duration(milliseconds: 100));
    return [];
  }

  @override
  Future<Artist?> getArtistById(String id) async {
    return null;
  }

  @override
  Future<List<Song>> getSongsByArtist(String artistId) async {
    return [];
  }
}

class AlbumRepositoryImpl implements IAlbumRepository {
  @override
  Future<List<Album>> fetchAllAlbums() async {
    await Future.delayed(const Duration(milliseconds: 100));
    return [];
  }

  @override
  Future<Album?> getAlbumById(String id) async {
    return null;
  }

  @override
  Future<List<Song>> getSongsByAlbum(String albumId) async {
    return [];
  }
}

class LocalSettingsRepositoryImpl implements ILocalSettingsRepository {
  AppSettings _currentSettings = AppSettings();
  static const _themeBackgroundKey = 'theme_background_color';
  static const _themeTextKey = 'theme_text_color';
  static const _backgroundImagePathKey = 'background_image_path';
  static const _backgroundImageScaleKey = 'background_image_scale';
  static const _backgroundImageOffsetXKey = 'background_image_offset_x';
  static const _backgroundImageOffsetYKey = 'background_image_offset_y';
  static const _backgroundImageOpacityKey = 'background_image_opacity';
  static const _backgroundImageBlurKey = 'background_image_blur';
  static const _backgroundImageBrightnessKey = 'background_image_brightness';
  static const _silenceSkipEnabledKey = 'silence_skip_enabled';
  static const _silenceSkipThresholdKey = 'silence_skip_threshold';
  static const _showLyricsBackgroundKey = 'show_lyrics_background';
  static const _lyricsFontSizeKey = 'lyrics_font_size';
  static const _lyricsContextLinesKey = 'lyrics_context_lines';
  static const _languageKey = 'app_locale';

  @override
  Future<AppSettings> getSettings() async {
    await Future.delayed(const Duration(milliseconds: 100));
    final prefs = await SharedPreferences.getInstance();
    final bg = prefs.getInt(_themeBackgroundKey);
    final text = prefs.getInt(_themeTextKey);
    final bgImagePath = prefs.getString(_backgroundImagePathKey);
    final bgImageScale = prefs.getDouble(_backgroundImageScaleKey);
    final bgImageOffsetX = prefs.getDouble(_backgroundImageOffsetXKey);
    final bgImageOffsetY = prefs.getDouble(_backgroundImageOffsetYKey);
    final bgImageOpacity = prefs.getDouble(_backgroundImageOpacityKey);
    final bgImageBlur = prefs.getDouble(_backgroundImageBlurKey);
    final bgImageBrightness = prefs.getDouble(_backgroundImageBrightnessKey);
    final silenceSkipEnabled = prefs.getBool(_silenceSkipEnabledKey);
    final silenceSkipThreshold = prefs.getInt(_silenceSkipThresholdKey);
    final showLyricsBackground = prefs.getBool(_showLyricsBackgroundKey);
    final lyricsFontSize = prefs.getDouble(_lyricsFontSizeKey);
    final lyricsContextLines = prefs.getInt(_lyricsContextLinesKey);
    final locale = prefs.getString(_languageKey);
    _currentSettings = _currentSettings.copyWith(
      themeBackgroundColor: bg ?? _currentSettings.themeBackgroundColor,
      themeTextColor: text ?? _currentSettings.themeTextColor,
      backgroundImagePath: bgImagePath ?? _currentSettings.backgroundImagePath,
      backgroundImageScale:
          bgImageScale ?? _currentSettings.backgroundImageScale,
      backgroundImageOffsetX:
          bgImageOffsetX ?? _currentSettings.backgroundImageOffsetX,
      backgroundImageOffsetY:
          bgImageOffsetY ?? _currentSettings.backgroundImageOffsetY,
      backgroundImageOpacity:
          bgImageOpacity ?? _currentSettings.backgroundImageOpacity,
      backgroundImageBlurSigma:
          bgImageBlur ?? _currentSettings.backgroundImageBlurSigma,
      backgroundImageBrightness:
          bgImageBrightness ?? _currentSettings.backgroundImageBrightness,
      silenceSkipEnabled:
          silenceSkipEnabled ?? _currentSettings.silenceSkipEnabled,
      silenceSkipThreshold:
          silenceSkipThreshold ?? _currentSettings.silenceSkipThreshold,
      // update nested lyricsSettings
      lyricsSettings: _currentSettings.lyricsSettings.copyWith(
        showBackground: showLyricsBackground ??
            _currentSettings.lyricsSettings.showBackground,
        fontSize: lyricsFontSize ?? _currentSettings.lyricsSettings.fontSize,
        contextLines:
            lyricsContextLines ?? _currentSettings.lyricsSettings.contextLines,
      ),
      locale: locale ?? _currentSettings.locale,
    );
    return _currentSettings;
  }

  @override
  Future<void> saveSettings(AppSettings settings) async {
    _currentSettings = settings;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_themeBackgroundKey, settings.themeBackgroundColor);
    await prefs.setInt(_themeTextKey, settings.themeTextColor);
    if (settings.backgroundImagePath != null &&
        settings.backgroundImagePath!.isNotEmpty) {
      await prefs.setString(
          _backgroundImagePathKey, settings.backgroundImagePath!);
    } else {
      await prefs.remove(_backgroundImagePathKey);
    }
    await prefs.setDouble(
        _backgroundImageScaleKey, settings.backgroundImageScale);
    await prefs.setDouble(
        _backgroundImageOffsetXKey, settings.backgroundImageOffsetX);
    await prefs.setDouble(
        _backgroundImageOffsetYKey, settings.backgroundImageOffsetY);
    await prefs.setDouble(
        _backgroundImageOpacityKey, settings.backgroundImageOpacity);
    await prefs.setDouble(
        _backgroundImageBlurKey, settings.backgroundImageBlurSigma);
    await prefs.setDouble(
        _backgroundImageBrightnessKey, settings.backgroundImageBrightness);
    await prefs.setBool(_silenceSkipEnabledKey, settings.silenceSkipEnabled);
    await prefs.setInt(_silenceSkipThresholdKey, settings.silenceSkipThreshold);
    await prefs.setBool(
        _showLyricsBackgroundKey, settings.lyricsSettings.showBackground);
    await prefs.setDouble(_lyricsFontSizeKey, settings.lyricsSettings.fontSize);
    await prefs.setInt(
        _lyricsContextLinesKey, settings.lyricsSettings.contextLines);
    await prefs.setString(_languageKey, settings.locale);
  }
}

class SearchRepositoryImpl implements ISearchRepository {
  final IMusicRepository musicRepository;
  final IPlaylistRepository playlistRepository;

  SearchRepositoryImpl(this.musicRepository, this.playlistRepository);

  @override
  Future<List<Song>> searchSongs(String query) async {
    final library = await musicRepository.fetchLibrary();
    final lowerQuery = query.toLowerCase();
    return library
        .where((song) =>
            song.title.toLowerCase().contains(lowerQuery) ||
            song.artist.toLowerCase().contains(lowerQuery) ||
            song.album.toLowerCase().contains(lowerQuery))
        .toList();
  }

  @override
  Future<List<Artist>> searchArtists(String query) async {
    final library = await musicRepository.fetchLibrary();
    final lowerQuery = query.toLowerCase();
    final Map<String, List<Song>> grouped = {};

    for (final song in library) {
      if (!song.artist.toLowerCase().contains(lowerQuery)) continue;
      grouped.putIfAbsent(song.artist, () => []).add(song);
    }

    return grouped.entries.map((entry) {
      final name = entry.key;
      final songs = entry.value;
      return Artist(
        id: name,
        name: name,
        songIds: songs.map((s) => s.id).toList(),
        imageUrl: songs.first.artworkUrl,
      );
    }).toList();
  }

  @override
  Future<List<Album>> searchAlbums(String query) async {
    final library = await musicRepository.fetchLibrary();
    final lowerQuery = query.toLowerCase();
    final Map<String, List<Song>> grouped = {};

    for (final song in library) {
      if (!song.album.toLowerCase().contains(lowerQuery)) continue;
      final key = '${song.album}__${song.artist}';
      grouped.putIfAbsent(key, () => []).add(song);
    }

    return grouped.entries.map((entry) {
      final songs = entry.value;
      final first = songs.first;
      return Album(
        id: entry.key,
        name: first.album,
        artist: first.artist,
        coverUrl: first.artworkUrl,
        songIds: songs.map((s) => s.id).toList(),
      );
    }).toList();
  }

  @override
  Future<List<Playlist>> searchPlaylists(String query) async {
    final playlists = await playlistRepository.fetchAllPlaylists();
    final lowerQuery = query.toLowerCase();
    return playlists
        .where((p) => p.name.toLowerCase().contains(lowerQuery))
        .toList();
  }
}

// ============================================================================
// Riverpod Providers
// ============================================================================

final musicRepositoryProvider = Provider<IMusicRepository>((ref) {
  return MusicDbRepositoryImpl();
});

final playlistRepositoryProvider = Provider<IPlaylistRepository>((ref) {
  return PlaylistRepositoryImpl();
});

final artistRepositoryProvider = Provider<IArtistRepository>((ref) {
  return ArtistRepositoryImpl();
});

final albumRepositoryProvider = Provider<IAlbumRepository>((ref) {
  return AlbumRepositoryImpl();
});

final settingsRepositoryProvider = Provider<ILocalSettingsRepository>((ref) {
  return LocalSettingsRepositoryImpl();
});

final searchRepositoryProvider = Provider<ISearchRepository>((ref) {
  final musicRepo = ref.watch(musicRepositoryProvider);
  final playlistRepo = ref.watch(playlistRepositoryProvider);
  return SearchRepositoryImpl(musicRepo, playlistRepo);
});

// YouTube service removed for release builds. Provider intentionally omitted.

final localAudioServiceProvider = Provider<ILocalAudioService>((ref) {
  return LocalAudioServiceImpl();
});
