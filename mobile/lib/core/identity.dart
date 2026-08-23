import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'constants.dart';

class UserIdentity {
  final String userId;
  final String displayName;
  final String teamId;

  const UserIdentity({
    required this.userId,
    required this.displayName,
    required this.teamId,
  });

  static const techA = UserIdentity(
    userId: AppConstants.userAId,
    displayName: AppConstants.userALabel,
    teamId: AppConstants.defaultTeamId,
  );

  static const techB = UserIdentity(
    userId: AppConstants.userBId,
    displayName: AppConstants.userBLabel,
    teamId: AppConstants.defaultTeamId,
  );

  bool get isTechA => userId == AppConstants.userAId;
}

class IdentityNotifier extends Notifier<UserIdentity> {
  @override
  UserIdentity build() => UserIdentity.techA;

  void switchUser(UserIdentity identity) {
    state = identity;
  }

  void toggle() {
    state = state.isTechA ? UserIdentity.techB : UserIdentity.techA;
  }
}

final identityProvider =
    NotifierProvider<IdentityNotifier, UserIdentity>(IdentityNotifier.new);
