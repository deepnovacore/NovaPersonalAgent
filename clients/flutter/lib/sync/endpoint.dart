/// [path] under a hub or push gateway address that may carry a path prefix
/// (`https://example.org/space/hub` serves `…/space/hub/v1/chain`): the base
/// counts as a directory, and a leading `/` on [path] does not escape it.
Uri underBase(Uri base, String path) {
  final root = base.replace(
    path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/',
  );
  return root.resolve(path.replaceFirst(RegExp(r'^/+'), ''));
}
