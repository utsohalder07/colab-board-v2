import 'package:flutter/material.dart';

import 'screens/home_screen.dart';

void main() => runApp(const CollabBoardApp());

class CollabBoardApp extends StatelessWidget {
  const CollabBoardApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CollabBoard',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF3F51B5)),
      darkTheme: ThemeData(
          useMaterial3: true, colorSchemeSeed: const Color(0xFF3F51B5), brightness: Brightness.dark),
      home: const HomeScreen(),
    );
  }
}
