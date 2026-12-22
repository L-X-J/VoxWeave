import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

void downloadJson(String json, String fileName) {
  final body = web.document.body;
  if (body == null) throw StateError('The document is not ready.');

  final blob = web.Blob(
    <JSString>[json.toJS].toJS,
    web.BlobPropertyBag(type: 'application/json;charset=utf-8'),
  );
  final url = web.URL.createObjectURL(blob);
  final link = web.HTMLAnchorElement()
    ..href = url
    ..download = fileName;
  try {
    body.appendChild(link);
    link.click();
  } finally {
    link.remove();
    // Give browsers time to begin reading the object URL for the download.
    Timer(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
  }
}
