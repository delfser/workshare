import '../models/project_activity_log.dart';
import 'firebase_service.dart';

class ProjectActivityLogService {
  Stream<List<ProjectActivityLog>> streamLogs(String projectId) {
    return FirebaseService.projectActivityLogsFor(projectId)
        .snapshots()
        .map((snapshot) {
      final logs = snapshot.docs
          .map((doc) => ProjectActivityLog.fromMap(doc.id, doc.data()))
          .toList();
      logs.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return logs;
    });
  }

  Future<void> addLog({
    required String projectId,
    required String action,
    required String message,
    String? actorUserId,
    String? actorEmail,
  }) async {
    final uid = actorUserId ?? FirebaseService.auth.currentUser?.uid;
    if (uid == null || uid.isEmpty) return;

    final email = (actorEmail ?? FirebaseService.auth.currentUser?.email ?? '')
        .trim()
        .toLowerCase();

    final doc = FirebaseService.projectActivityLogsFor(projectId).doc();
    final now = FirebaseService.now();
    await doc.set({
      'id': doc.id,
      'projectId': projectId,
      'actorUserId': uid,
      'actorEmail': email,
      'action': action,
      'message': message,
      'createdAt': now,
    });

    // Best-effort touch to surface "Zuletzt bearbeitet" in project lists.
    try {
      await FirebaseService.projects.doc(projectId).update({'updatedAt': now});
    } catch (_) {}
  }
}
