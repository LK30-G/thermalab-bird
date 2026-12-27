// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'app_strings.dart';

const amber = Color(0xFFD4A84B);
const chipRadius = BorderRadius.all(Radius.circular(10));
const cardRadius = BorderRadius.all(Radius.circular(16));
const panelRadius = BorderRadius.all(Radius.circular(20));
const sheetRadius = BorderRadius.vertical(top: Radius.circular(24));

void offerUndo(BuildContext context, String label, VoidCallback undo) {
  final strings = AppStrings.of(context);
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(
          12,
          0,
          12,
          label == 'Reset defaults' ? 12 : 212,
        ),
        content: Text(strings.text(label)),
        action: SnackBarAction(label: strings.text('Undo'), onPressed: undo),
      ),
    );
}
