import 'dart:io';

const _schemas = 'drift_schemas/database/';

const _steps = [
  [
    'drift_dev',
    'schema',
    'steps',
    _schemas,
    'lib/data/services/database/database.steps.dart',
  ],
  [
    'drift_dev',
    'schema',
    'generate',
    '--data-classes',
    '--companions',
    _schemas,
    'test/drift/database/generated/',
  ],
  ['build_runner', 'build', '--delete-conflicting-outputs'],
];

Future<void> main() async {
  Directory.current = File.fromUri(Platform.script).parent.parent;
  for (final step in _steps) {
    stdout.writeln('== dart run ${step.join(' ')}');
    final process = await Process.start(Platform.resolvedExecutable, [
      'run',
      ...step,
    ], mode: ProcessStartMode.inheritStdio);
    final code = await process.exitCode;
    if (code != 0) {
      stderr.writeln('dart run ${step.first} failed (exit $code)');
      exit(code);
    }
  }
}
