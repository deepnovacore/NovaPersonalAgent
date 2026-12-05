import 'package:nova_mobile/space/space_storage.dart';

class MemorySpacePersistence implements SpacePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String value) async => this.value = value;
}
