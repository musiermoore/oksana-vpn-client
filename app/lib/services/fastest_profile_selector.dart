import '../models/subscription_profile.dart';

/// Probe only a bounded, caller-supplied list from the active provider. The
/// result is a real HTTP-over-profile measurement, not a TCP ping or stale UI value.
class FastestProfileSelector {
  const FastestProfileSelector({this.maxCandidates = 16, this.parallelism = 3});
  final int maxCandidates;
  final int parallelism;

  Future<List<SubscriptionProfile>> workingProfiles({
    required List<SubscriptionProfile> candidates,
    required Future<int> Function(SubscriptionProfile) probe,
    required bool Function() isCurrent,
  }) async {
    final list = candidates.take(maxCandidates).toList(growable: false);
    final scores = <int, int>{};
    var next = 0;
    Future<void> worker() async {
      while (isCurrent() && next < list.length) {
        final index = next++;
        try {
          final result =
              await probe(list[index]).timeout(const Duration(seconds: 35));
          if (isCurrent() && result >= 0) scores[index] = result;
        } catch (_) {
          // Failed probes are never selected as the fastest working server.
        }
      }
    }

    await Future.wait(List.generate(parallelism.clamp(1, 4), (_) => worker()));
    if (!isCurrent()) return const [];
    final order = scores.keys.toList()
      ..sort((a, b) {
        final compare = scores[a]!.compareTo(scores[b]!);
        return compare != 0 ? compare : a.compareTo(b);
      });
    return order.map((index) => list[index]).toList(growable: false);
  }
}
