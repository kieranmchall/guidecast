import 'dart:io';

import 'android_reset.dart';
import 'android_test_store.dart';

void main() {
  androidResetContract(
    () async => Directory.systemTemp,
    AndroidTestStore().open,
  );
}
