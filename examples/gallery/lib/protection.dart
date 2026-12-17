import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show runApp;

void main() => runApp(
  GcApp(
    home: GcPage(
      title: 'Group protection',
      body: GcForm(
        children: [
          GcButton(
            label: 'Drama',
            locked: true,
            onPressed: () {},
            autofocus: true,
          ),
          GcButton(label: 'Travel', selected: true, onPressed: () {}),
          GcPasswordField(label: 'Current PIN', onChanged: (_) {}),
          const GcButton(label: 'Unlock group', onPressed: null),
        ],
      ),
    ),
  ),
);
