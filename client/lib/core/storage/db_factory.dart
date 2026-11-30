import 'package:sembast/sembast.dart';

import 'db_factory_io.dart' if (dart.library.js_interop) 'db_factory_web.dart' as impl;

/// Web: IndexedDB. Android: archivo en el directorio privado de la app.
Future<DatabaseFactory> platformDatabaseFactory() => impl.platformDatabaseFactory();
