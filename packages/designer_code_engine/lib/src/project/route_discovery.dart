import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:path/path.dart' as p;

/// Finds the app's navigation targets for "Navigate to route…" actions:
/// `MaterialApp/CupertinoApp/WidgetsApp(routes: {'/x': …})` keys and
/// go_router `GoRoute(path: '/x', name: 'x')` declarations.
///
/// Syntax-only (parseString): fast, works on files with errors, and route
/// tables are literals in practice.
abstract final class RouteDiscovery {
  static List<Map<String, Object?>> discover(String projectRoot) {
    final Directory lib = Directory(p.join(projectRoot, 'lib'));
    if (!lib.existsSync()) return const <Map<String, Object?>>[];
    final _RouteVisitor visitor = _RouteVisitor();
    for (final File file in lib.listSync(recursive: true).whereType<File>().where((File f) => f.path.endsWith('.dart'))) {
      final ParseStringResult result = parseString(content: file.readAsStringSync(), path: file.path, throwIfDiagnostics: false);
      visitor.file = p.relative(file.path, from: projectRoot).replaceAll(r'\', '/');
      visitor.lineInfo = result.lineInfo;
      result.unit.accept(visitor);
    }
    return visitor.routes;
  }
}

class _RouteVisitor extends RecursiveAstVisitor<void> {
  final List<Map<String, Object?>> routes = <Map<String, Object?>>[];
  late String file;
  late dynamic lineInfo;

  static const Set<String> _apps = <String>{'MaterialApp', 'CupertinoApp', 'WidgetsApp'};

  void _call(String name, ArgumentList args, int offset) {
    String? literal(String key) {
      for (final Argument a in args.arguments) {
        if (a is NamedArgument && a.name.lexeme == key) {
          final Expression v = a.argumentExpression;
          if (v is SimpleStringLiteral) return v.value;
        }
      }
      return null;
    }

    if (name == 'GoRoute') {
      final String? path = literal('path');
      if (path != null) {
        routes.add(<String, Object?>{
          'kind': 'goRouter',
          'path': path,
          'name': ?literal('name'),
          'file': file,
          'line': lineInfo.getLocation(offset).lineNumber,
        });
      }
    } else if (_apps.contains(name)) {
      for (final Argument a in args.arguments) {
        if (a is! NamedArgument || a.name.lexeme != 'routes') continue;
        final Expression v = a.argumentExpression;
        if (v is! SetOrMapLiteral) continue;
        for (final CollectionElement e in v.elements) {
          if (e is MapLiteralEntry && e.key is SimpleStringLiteral) {
            routes.add(<String, Object?>{
              'kind': 'named',
              'path': (e.key as SimpleStringLiteral).value,
              'file': file,
              'line': lineInfo.getLocation(e.offset).lineNumber,
            });
          }
        }
      }
    }
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null) _call(node.methodName.name, node.argumentList, node.offset);
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _call(node.constructorName.type.name.lexeme, node.argumentList, node.offset);
    super.visitInstanceCreationExpression(node);
  }
}
