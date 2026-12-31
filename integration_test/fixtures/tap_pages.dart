// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:typed_data';

/// Two pages with a blue reference mark on page 1 and a green mark on page 2.
/// Both pages are blank below the mark. ASCII keeps offsets byte-accurate.
Uint8List tapPagesPdf() {
  String stream(String color) {
    final data = '$color rg 12 382 36 6 re f\n';
    return '<< /Length ${data.length} >>\nstream\n${data}endstream';
  }

  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    for (final id in [5, 6])
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents $id 0 R >>',
    stream('0 0.35 0.9'),
    stream('0 0.65 0.35'),
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (index, object) in objects.indexed) {
    offsets.add(pdf.length);
    pdf.write('${index + 1} 0 obj\n$object\nendobj\n');
  }
  final start = pdf.length;
  pdf.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$start\n%%EOF\n',
  );
  return ascii.encode(pdf.toString());
}
