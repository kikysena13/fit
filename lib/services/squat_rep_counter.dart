class SquatRepCounter {
  int repetitions = 0;
  bool _hasReachedStandingPosition = false;
  bool _isSquatting = false;

  bool registerKneeAngle(double angle) {
    if (angle >= 155) {
      _hasReachedStandingPosition = true;
      if (_isSquatting) {
        _isSquatting = false;
        repetitions++;
        return true;
      }
    } else if (angle <= 100 && _hasReachedStandingPosition) {
      _isSquatting = true;
    }

    return false;
  }
}
