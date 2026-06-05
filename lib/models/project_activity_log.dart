class ProjectActivityLog {
  const ProjectActivityLog({
    required this.id,
    required this.projectId,
    required this.actorUserId,
    required this.actorEmail,
    required this.action,
    required this.message,
    required this.createdAt,
  });

  final String id;
  final String projectId;
  final String actorUserId;
  final String actorEmail;
  final String action;
  final String message;
  final DateTime createdAt;

  factory ProjectActivityLog.fromMap(String id, Map<String, dynamic> map) {
    final rawCreatedAt = map['createdAt'];
    final createdAt = rawCreatedAt == null
        ? DateTime.now()
        : (rawCreatedAt as dynamic).toDate() as DateTime;
    return ProjectActivityLog(
      id: id,
      projectId: map['projectId'] as String? ?? '',
      actorUserId: map['actorUserId'] as String? ?? '',
      actorEmail: map['actorEmail'] as String? ?? '',
      action: map['action'] as String? ?? '',
      message: map['message'] as String? ?? '',
      createdAt: createdAt,
    );
  }
}
