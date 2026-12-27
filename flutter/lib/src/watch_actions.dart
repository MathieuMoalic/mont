/// The results of a watch-control session, one per action.
///
/// Throws when the session ended before running them, or on the first action
/// that failed; [onOk] sees every action that succeeded before that.
List<Map<String, dynamic>> checkWatchActions(
  Map<String, dynamic> outcome, {
  void Function(Map<String, dynamic> result)? onOk,
}) {
  final results =
      (outcome['controls_results'] as List?)
          ?.whereType<Map<String, dynamic>>()
          .toList() ??
      const <Map<String, dynamic>>[];
  if (results.isEmpty) {
    throw Exception(_sessionProblem('${outcome['reason'] ?? 'unknown'}'));
  }
  for (final r in results) {
    if (r['status'] != 'ok') {
      final problem = r['error'] ?? r['status'] ?? 'unknown error';
      throw Exception('${r['action'] ?? 'Watch action'} failed: $problem');
    }
    onOk?.call(r);
  }
  return results;
}

String _sessionProblem(String reason) => switch (reason) {
  'watch_not_found' => 'Watch not found. Is it nearby and not in use?',
  'watch_busy' => 'The watch is busy with a sync. Try again in a minute',
  'timeout' => 'The watch did not answer in time',
  'no_auth' => 'Log in again',
  'server_unreachable' => 'Server unreachable',
  _ => 'Could not reach the watch ($reason)',
};
