import 'dart:convert';
import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'images.dart';
import 'util.dart';

const _title = 'Sheetopia';
const _taglineLines = ['Sheet music manager and viewer'];

/// Form factors to take the screenshots from, first match wins, with the
/// height of the window decoration to crop away.
const _sources = {'macos': 0, 'linux': 56};

const _browsers = [
  'chromium',
  'chromium-browser',
  'google-chrome',
  'google-chrome-stable',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Chromium.app/Contents/MacOS/Chromium',
];

/// Renders the 1024x500 Google Play feature graphic from the library and
/// annotate screenshots in [screenshotsDir] to feature-graphic.png in it.
/// Returns null if the run has no desktop screenshots.
Future<String?> renderFeatureGraphic(String screenshotsDir, String logDir) async {
  final source = _findSource(screenshotsDir);
  if (source == null) return null;
  final (library, annotate, crop) = source;

  String? browser;
  for (final candidate in _browsers) {
    if (p.isAbsolute(candidate) ? File(candidate).existsSync() : await which(candidate)) {
      browser = candidate;
      break;
    }
  }
  if (browser == null) throw ToolException('no Chrome or Chromium installed to render the feature graphic');

  final work = Directory(p.join(p.dirname(screenshotsDir), 'feature-graphic'));
  if (work.existsSync()) work.deleteSync(recursive: true);
  work.createSync(recursive: true);
  img.Image read(String path) {
    final image = decode(File(path).readAsBytesSync());
    return img.copyCrop(image, x: 0, y: crop, width: image.width, height: image.height - crop);
  }

  File(p.join(work.path, 'library.png')).writeAsBytesSync(encode(read(library)));
  File(p.join(work.path, 'page.png')).writeAsBytesSync(encode(_page(read(annotate))));
  for (final font in ['Roboto-Regular.ttf', 'Roboto-Medium.ttf']) {
    File(p.join(repoDir, 'assets', 'fonts', font)).copySync(p.join(work.path, font));
  }
  final html = File(p.join(work.path, 'feature-graphic.html'))..writeAsStringSync(_html());

  final capture = p.join(work.path, 'capture.png');
  await run(browser, [
    '--headless',
    '--disable-gpu',
    '--hide-scrollbars',
    '--no-first-run',
    '--user-data-dir=${p.join(work.path, 'profile')}',
    '--force-device-scale-factor=1',
    '--window-size=1024,500',
    '--screenshot=$capture',
    Uri.file(html.path).toString(),
  ], logFile: p.join(logDir, 'feature-graphic.log'));
  final image = decode(File(capture).readAsBytesSync());
  if (image.width != 1024 || image.height != 500) {
    throw ToolException('the feature graphic is ${image.width}x${image.height}, expected 1024x500');
  }
  final out = p.join(screenshotsDir, 'feature-graphic.png');
  File(out).writeAsBytesSync(encode(opaque(image)));
  return out;
}

(String, String, int)? _findSource(String screenshotsDir) {
  for (final MapEntry(key: formFactor, value: crop) in _sources.entries) {
    final dir = Directory(p.join(screenshotsDir, formFactor));
    if (!dir.existsSync()) continue;
    String? find(String scene) => dir
        .listSync()
        .map((f) => f.path)
        .where((f) => RegExp('^${RegExp.escape(scene)}(-.+)?\\.png\$').hasMatch(p.basename(f)))
        .firstOrNull;
    final library = find('library'), annotate = find('annotate');
    if (library != null && annotate != null) return (library, annotate, crop);
  }
  return null;
}

/// Crops the screenshot to the score page, the columns that are mostly white,
/// from the page's top edge down.
img.Image _page(img.Image image) {
  bool white(int x, int y) {
    final px = image.getPixel(x, y);
    return px.r > 245 && px.g > 245 && px.b > 245;
  }

  final columns = [
    for (var x = 0; x < image.width; x++)
      if (Iterable<int>.generate(image.height ~/ 8, (i) => i * 8).where((y) => white(x, y)).length > image.height ~/ 16)
        x,
  ];
  if (columns.isEmpty) throw ToolException('no score page in the annotate screenshot');
  final left = columns.first, right = columns.last;
  final top = Iterable<int>.generate(image.height).firstWhere((y) => white(left + 4, y), orElse: () => 0);
  return img.copyCrop(image, x: left, y: top, width: right - left + 1, height: image.height - top);
}

String _html() {
  const e = HtmlEscape();
  final tagline = _taglineLines.map(e.convert).join('<br>');
  return '''
<!doctype html>
<html><head><meta charset="utf-8">
<style>
  @font-face { font-family: "Roboto"; font-weight: 400; src: url("Roboto-Regular.ttf"); }
  @font-face { font-family: "Roboto"; font-weight: 500; src: url("Roboto-Medium.ttf"); }
  html, body { margin: 0; width: 1024px; height: 500px; overflow: hidden; }
  body { font-family: "Roboto"; background: #34107e; color: #fff; position: relative; }
  .text { position: absolute; left: 56px; top: 64px; }
  h1 { font-size: 60px; font-weight: 500; margin: 0; letter-spacing: -1.5px; line-height: 1; }
  p { font-size: 24px; line-height: 1.35; margin: 18px 0 0; color: #d2c3f2; }
  .shot { position: absolute; display: block; border-radius: 10px; }
  .library { left: 440px; top: 48px; width: 800px;
    box-shadow: 0 1px 2px rgba(0,0,0,.4), 0 20px 50px rgba(10,0,40,.5); }
  .page { left: 150px; top: 232px; width: 330px;
    box-shadow: 0 1px 2px rgba(0,0,0,.3), 0 16px 40px rgba(10,0,40,.5); }
</style></head>
<body>
  <div class="text"><h1>${e.convert(_title)}</h1><p>$tagline</p></div>
  <img class="shot library" src="library.png">
  <img class="shot page" src="page.png">
</body></html>
''';
}
