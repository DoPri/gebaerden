import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// Checks our container config against what browsers need.
void main() {
  final config = File('docker/default.conf.template').readAsStringSync();
  final policy = RegExp('Content-Security-Policy "([^"]*)"')
      .firstMatch(config)!
      .group(1)!;

  List<String> allowed(String directive) => policy
      .split(';')
      .map((part) => part.trim().split(' '))
      .firstWhere((part) => part.first == directive);

  test('stills and clips may load from where SignDict points', () {
    final still = Uri.parse(sampleVideo.thumbnailUrl!).origin;
    final clip = Uri.parse(sampleVideo.videoUrl!).origin;

    expect(allowed('img-src'), contains(still));
    expect(allowed('media-src'), contains(clip));
  });

  test('entries cached under an old host keep their media', () {
    const old = 'https://assets.wishlephant.com';

    expect(allowed('img-src'), contains(old));
    expect(allowed('media-src'), contains(old));
  });

  test('nothing about a visitor goes upstream', () {
    expect(config, contains('proxy_pass_request_headers off;'));
    expect(config, contains('proxy_hide_header Set-Cookie;'));
  });
}
