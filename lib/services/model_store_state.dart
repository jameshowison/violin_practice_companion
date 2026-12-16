/// Where the scanning models stand. Shared by both model sources
/// (`omr_model_source.dart`): the bundled one is always [ModelsReady].
sealed class ModelStoreState {
  const ModelStoreState();
}

/// Not on the device, and no download running (yet).
class ModelsAbsent extends ModelStoreState {
  const ModelsAbsent();
  @override
  String toString() => 'absent';
}

/// Held back until the device is on Wi-Fi. Not produced yet: the network
/// policy is Phase 3 of docs/omr-model-download-plan.md.
class ModelsWaitingForWifi extends ModelStoreState {
  const ModelsWaitingForWifi();
  @override
  String toString() => 'waitingForWifi';
}

class ModelsDownloading extends ModelStoreState {
  const ModelsDownloading(this.bytes, this.total);
  final int bytes;
  final int total;
  double get fraction => total == 0 ? 0 : bytes / total;
  @override
  bool operator ==(Object other) =>
      other is ModelsDownloading && other.bytes == bytes && other.total == total;
  @override
  int get hashCode => Object.hash(bytes, total);
  @override
  String toString() => 'downloading($bytes/$total)';
}

class ModelsReady extends ModelStoreState {
  const ModelsReady();
  @override
  String toString() => 'ready';
}

/// Why a download failed, for what the Scan sheet says.
enum ModelFailure {
  /// No connection, a timeout, a server error: try again later.
  network,

  /// Every mirror answered 404: the release is gone, so it needs an app update.
  notFound,

  /// The bytes didn't match the pinned size or SHA-256.
  checksum,

  /// No space left on the device.
  diskFull,

  /// Anything else (and a dev folder missing a file).
  other,
}

class ModelsFailed extends ModelStoreState {
  const ModelsFailed(this.reason, this.message);
  final ModelFailure reason;
  final String message;
  @override
  bool operator ==(Object other) =>
      other is ModelsFailed && other.reason == reason && other.message == message;
  @override
  int get hashCode => Object.hash(reason, message);
  @override
  String toString() => 'failed(${reason.name}: $message)';
}

/// What the app needs from wherever the models come from: a state to show,
/// a way to start getting them, and a resolver from homr_flutter's asset keys
/// to files (`OmrModels.inAssetDir(..., resolvePath:)`).
abstract interface class ScanModelSource {
  ModelStoreState get state;

  /// Every change of [state].
  Stream<ModelStoreState> get states;

  /// Checks the models, and fetches what is missing. Safe to call any number
  /// of times; calls while one runs share it. Never throws: a failure is a
  /// [ModelsFailed] state.
  Future<ModelStoreState> ensure();

  /// A file path for a model's asset key. Throws [ModelsNotReady] when the
  /// models aren't there yet.
  Future<String?> resolve(String assetKey);
}

class ModelsNotReady implements Exception {
  const ModelsNotReady(this.state);
  final ModelStoreState state;
  @override
  String toString() => 'The music-reading models for scanning are not on this '
      'device yet ($state).';
}
