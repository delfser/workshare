enum ProjectRole { owner, admin, worker, viewer }
enum ProjectStatus { inProgress, done }

enum InvitationStatus { pending, accepted, revoked }

enum WorkgroupRole { owner, admin, member }
enum CompanyRole { company_owner, company_admin, company_member }

extension ProjectRoleX on ProjectRole {
  String get value => name;

  static ProjectRole fromString(String raw) {
    final normalized = raw.trim().toLowerCase();
    return ProjectRole.values.firstWhere(
      (r) => r.name == normalized,
      orElse: () => ProjectRole.viewer,
    );
  }
}

extension ProjectStatusX on ProjectStatus {
  String get value {
    switch (this) {
      case ProjectStatus.inProgress:
        return 'in_progress';
      case ProjectStatus.done:
        return 'done';
    }
  }

  static ProjectStatus fromString(String raw) {
    final normalized = raw.trim().toLowerCase();
    switch (normalized) {
      case 'done':
        return ProjectStatus.done;
      case 'in_progress':
      default:
        return ProjectStatus.inProgress;
    }
  }
}

extension InvitationStatusX on InvitationStatus {
  String get value => name;

  static InvitationStatus fromString(String raw) {
    return InvitationStatus.values.firstWhere(
      (s) => s.name == raw,
      orElse: () => InvitationStatus.pending,
    );
  }
}

extension WorkgroupRoleX on WorkgroupRole {
  String get value => name;

  static WorkgroupRole fromString(String raw) {
    final normalized = raw.trim().toLowerCase();
    return WorkgroupRole.values.firstWhere(
      (r) => r.name == normalized,
      orElse: () => WorkgroupRole.member,
    );
  }
}

extension CompanyRoleX on CompanyRole {
  String get value => name;

  static CompanyRole fromString(String raw) {
    final normalized = raw.trim().toLowerCase();
    return CompanyRole.values.firstWhere(
      (r) => r.name == normalized,
      orElse: () => CompanyRole.company_member,
    );
  }
}
