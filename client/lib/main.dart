import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'config/env.dart';
import 'core/net/api_client.dart';
import 'core/net/ws_client.dart';
import 'core/storage/db_factory.dart';
import 'features/auth/auth_screen.dart';
import 'features/home/home_screen.dart';
import 'services/account_service.dart';
import 'services/messaging_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dbFactory = await platformDatabaseFactory();
  final account = AccountService(
    api: ApiClient(Env.apiBase),
    dbFactory: dbFactory,
    pbkdf2Iterations: Env.pbkdf2Iterations,
  );
  final ws = WsClient(Env.wsUrl);
  final messaging = MessagingService(account: account, ws: ws);

  runApp(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: account),
      Provider.value(value: ws),
      ChangeNotifierProvider.value(value: messaging),
    ],
    child: const EphemeralApp(),
  ));
}

class EphemeralApp extends StatelessWidget {
  const EphemeralApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ephemeral',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F766E), brightness: Brightness.dark),
        useMaterial3: true,
      ),
      home: Consumer<AccountService>(
        builder: (context, account, _) => account.isLoggedIn ? const HomeScreen() : const AuthScreen(),
      ),
    );
  }
}
