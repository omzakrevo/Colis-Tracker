import 'dart:ffi';

/// Type de processeur du téléphone : 'arm' (32 bits), 'arm64', ou null si autre.
String? processeurAndroid() => switch (Abi.current()) {
  Abi.androidArm => 'arm',
  Abi.androidArm64 => 'arm64',
  _ => null,
};
