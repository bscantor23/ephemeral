import 'package:path_provider/path_provider.dart';
import 'package:sembast/sembast_io.dart';

/// En Android las bases de datos quedan en el directorio privado de la app.
Future<DatabaseFactory> platformDatabaseFactory() async {
  final dir = await getApplicationSupportDirectory();
  return createDatabaseFactoryIo(rootPath: dir.path);
}
