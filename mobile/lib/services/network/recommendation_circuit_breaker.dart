/// 2-strike / 5-minute cooldown circuit breaker with single in-flight half-open
/// probe guard for backend recommendation calls.
class RecommendationCircuitBreaker {
  int _consecutiveFailures = 0;
  DateTime? _openUntil;
  bool _halfOpenInFlight = false;

  void reset() {
    _consecutiveFailures = 0;
    _openUntil = null;
    _halfOpenInFlight = false;
  }

  bool isOpen({DateTime? now}) {
    final openUntil = _openUntil;
    if (openUntil == null) return false;
    return (now ?? DateTime.now()).isBefore(openUntil);
  }

  /// Returns `true` if a request may proceed, and sets [isHalfOpenProbe] when
  /// this call is the single allowed recovery probe after cooldown expiry.
  ({bool allowed, bool isHalfOpenProbe}) tryAcquire({DateTime? now}) {
    final openUntil = _openUntil;
    if (openUntil == null) {
      return (allowed: true, isHalfOpenProbe: false);
    }
    if ((now ?? DateTime.now()).isBefore(openUntil)) {
      return (allowed: false, isHalfOpenProbe: false);
    }
    if (_halfOpenInFlight) {
      return (allowed: false, isHalfOpenProbe: false);
    }
    _halfOpenInFlight = true;
    return (allowed: true, isHalfOpenProbe: true);
  }

  void recordSuccess() {
    _consecutiveFailures = 0;
    _openUntil = null;
  }

  void recordFailure({DateTime? now}) {
    _consecutiveFailures++;
    if (_consecutiveFailures >= 2) {
      _openUntil = (now ?? DateTime.now()).add(const Duration(minutes: 5));
    }
  }

  void releaseProbe(bool wasHalfOpenProbe) {
    if (wasHalfOpenProbe) {
      _halfOpenInFlight = false;
    }
  }
}
