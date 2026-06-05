import '../models/work_log.dart';
import 'firebase_service.dart';
import 'project_activity_log_service.dart';

class WorkLogService {
  final _logService = ProjectActivityLogService();

  Future<void> _logSafe({
    required String projectId,
    required String action,
    required String message,
  }) async {
    try {
      await _logService.addLog(
        projectId: projectId,
        action: action,
        message: message,
      );
    } catch (_) {}
  }

  List<WorkLog> _sortLogs(List<WorkLog> logs) {
    logs.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return logs;
  }

  Stream<List<WorkLog>> streamWorkLogs(String projectId) {
    return FirebaseService.workLogs
        .where('projectId', isEqualTo: projectId)
        .snapshots()
        .map((snapshot) => _sortLogs(
              snapshot.docs
                  .map((doc) => WorkLog.fromMap(doc.id, doc.data()))
                  .toList(),
            ));
  }

  Future<List<WorkLog>> fetchWorkLogs(String projectId) async {
    final snapshot = await FirebaseService.workLogs
        .where('projectId', isEqualTo: projectId)
        .get()
        .timeout(const Duration(seconds: 15));
    return _sortLogs(snapshot.docs
        .map((doc) => WorkLog.fromMap(doc.id, doc.data()))
        .toList());
  }

  Future<void> addWorkLog({
    required String projectId,
    required double hours,
    required String worker,
    required String createdBy,
  }) async {
    final doc = FirebaseService.workLogs.doc();
    final now = FirebaseService.now();
    await doc.set({
      'id': doc.id,
      'projectId': projectId,
      'hours': hours,
      'worker': worker.trim(),
      'createdBy': createdBy,
      'createdAt': now,
      'updatedAt': now,
    });
    await _logSafe(
      projectId: projectId,
      action: 'worklog_added',
      message:
          'Arbeitszeit hinzugefügt: ${hours.toStringAsFixed(hours == hours.roundToDouble() ? 0 : 2)} h ($worker).',
    );
  }

  Future<void> deleteWorkLog(String id) async {
    String? projectId;
    String worker = '';
    double hours = 0;
    try {
      final existing = await FirebaseService.workLogs.doc(id).get();
      final data = existing.data();
      projectId = data?['projectId'] as String?;
      worker = ((data?['worker'] as String?) ?? '').trim();
      hours = (data?['hours'] as num?)?.toDouble() ?? 0;
    } catch (_) {}

    await FirebaseService.workLogs.doc(id).delete();
    if (projectId != null && projectId.isNotEmpty) {
      await _logSafe(
        projectId: projectId,
        action: 'worklog_deleted',
        message:
            'Arbeitszeit gelöscht: ${hours.toStringAsFixed(hours == hours.roundToDouble() ? 0 : 2)} h (${worker.isEmpty ? 'Unbekannt' : worker}).',
      );
    }
  }

  Future<void> updateWorkLog({
    required String id,
    required double hours,
    required String worker,
  }) async {
    String? projectId;
    try {
      final existing = await FirebaseService.workLogs.doc(id).get();
      projectId = existing.data()?['projectId'] as String?;
    } catch (_) {}

    await FirebaseService.workLogs.doc(id).update({
      'hours': hours,
      'worker': worker.trim(),
      'updatedAt': FirebaseService.now(),
    });
    if (projectId != null && projectId.isNotEmpty) {
      await _logSafe(
        projectId: projectId,
        action: 'worklog_updated',
        message:
            'Arbeitszeit bearbeitet: ${hours.toStringAsFixed(hours == hours.roundToDouble() ? 0 : 2)} h (${worker.trim().isEmpty ? 'Unbekannt' : worker.trim()}).',
      );
    }
  }
}
