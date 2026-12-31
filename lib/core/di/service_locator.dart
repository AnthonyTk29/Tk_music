import 'package:get_it/get_it.dart';
import 'package:audio_service/audio_service.dart';

import 'package:tk_music/data/datasources/song_local_datasource.dart';
import 'package:tk_music/data/repositories/android_audio_import_repository.dart';
import 'package:tk_music/data/repositories/profile_repository_impl.dart';
import 'package:tk_music/data/repositories/song_repository_impl.dart';
import 'package:tk_music/domain/repositories/audio_import_repository.dart';
import 'package:tk_music/domain/repositories/profile_repository.dart';
import 'package:tk_music/domain/repositories/song_repository.dart';
import 'package:tk_music/domain/usecases/get_songs.dart';
import 'package:tk_music/domain/usecases/request_permission.dart';
import 'package:tk_music/services/platform_hooks.dart';

final sl = GetIt.instance;

void initServiceLocator(AudioHandler? handler) {
  // Fuera de Android no hay MediaStore: el arranque de desktop y el de iOS
  // registran su propia biblioteca (los discos o la carpeta de la app).
  final songRepository = PlatformHooks.songRepository;
  if (songRepository != null) {
    sl.registerLazySingleton<SongRepository>(songRepository);
    sl.registerLazySingleton<AudioImportRepository>(
        PlatformHooks.audioImportRepository!);
  } else {
    sl.registerLazySingleton(SongLocalDatasource.new);
    sl.registerLazySingleton<SongRepository>(
      () => SongRepositoryImpl(datasource: sl()),
    );
    sl.registerLazySingleton<AudioImportRepository>(
        AndroidAudioImportRepository.new);
  }
  sl.registerLazySingleton(() => GetSongs(sl()));
  sl.registerLazySingleton(() => RequestPermission(sl()));
  sl.registerLazySingleton<ProfileRepository>(ProfileRepositoryImpl.new);
  if (handler != null) {
    sl.registerLazySingleton<AudioHandler>(() => handler);
  }
}

bool get isAudioAvailable => sl.isRegistered<AudioHandler>();
