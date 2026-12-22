import 'package:material_ui/material_ui.dart';

/// Shows [text] in a snack bar.
void showMessage(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
