import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      throw UnsupportedError('TIVA AI currently supports Android only.');
    }

    if (defaultTargetPlatform == TargetPlatform.android) {
      return android;
    }

    throw UnsupportedError('Unsupported Firebase platform.');
  }

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyCIjmCr02aTXDE2PU1WjNyUL_MW1uhrh84',
    appId: '1:705764200474:android:423f7f5f8dc2ebd93f01a3',
    messagingSenderId: '705764200474',
    projectId: 'tiva-ai-a9bca',
    storageBucket: 'tiva-ai-a9bca.firebasestorage.app',
  );
}
