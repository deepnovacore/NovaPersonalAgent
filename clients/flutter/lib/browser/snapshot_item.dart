/// One interactive element of a page snapshot, as emitted by
/// assets/browser/page.js (docs/browser-tools.md, section 2).
class SnapshotItem {
  const SnapshotItem({
    required this.index,
    required this.role,
    required this.name,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.value,
    this.href,
    this.length,
    this.form,
    this.sensitive = false,
    this.submit = false,
    this.inForm = false,
    this.crossOrigin = false,
    this.disabled = false,
    this.checked,
    this.selected,
    this.expanded,
  });

  /// 1-based index within its snapshot; the model sees it as `@e<index>`.
  final int index;
  final String role, name;

  /// CSS pixels of the top-level viewport.
  final double x, y, w, h;

  /// Current value; always null for a sensitive item.
  final String? value;
  final String? href;

  /// Number of characters in a sensitive field.
  final int? length;

  /// Number of the enclosing form within the snapshot, when [inForm].
  final int? form;
  final bool sensitive, submit, inForm, crossOrigin, disabled;
  final bool? checked, selected, expanded;

  String get ref => '@e$index';
  bool get editable => role == 'textbox' || role == 'searchbox';
}
