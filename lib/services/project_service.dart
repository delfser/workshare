import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:rxdart/rxdart.dart';

import '../models/enums.dart';
import '../models/project.dart';
import '../models/project_member.dart';
import 'firebase_service.dart';
import 'notification_service.dart';
import 'project_activity_log_service.dart';

enum JoinByCodeResult { joined, alreadyMember }

class JoinByCodeOutcome {
  const JoinByCodeOutcome({
    required this.result,
    required this.projectId,
  });

  final JoinByCodeResult result;
  final String projectId;
}

enum MergeProjectOutcome { fullMerged, copiedOnly }

class ProjectService {
  static const _joinAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  final _random = Random.secure();
  final _notificationService = NotificationService();
  final _activityLogService = ProjectActivityLogService();

  Future<void> _logSafe({
    required String projectId,
    required String action,
    required String message,
  }) async {
    try {
      await _activityLogService.addLog(
        projectId: projectId,
        action: action,
        message: message,
      );
    } catch (_) {}
  }

  String _generateJoinCode([int length = 6]) {
    return List.generate(
            length, (_) => _joinAlphabet[_random.nextInt(_joinAlphabet.length)])
        .join();
  }

  Future<String> _allocateUniqueJoinCode() async {
    try {
      for (var i = 0; i < 20; i++) {
        final code = _generateJoinCode();
        final exists = await FirebaseService.projectJoinCodes
            .doc(code)
            .get()
            .timeout(const Duration(milliseconds: 1200));
        if (!exists.exists) return code;
      }
    } catch (_) {
      // Offline fallback: still allow local create; collision risk is very low.
      return _generateJoinCode();
    }
    throw StateError('Kein freier Projektcode verfügbar.');
  }

  Stream<List<ProjectMember>> streamUserMemberships(String uid) {
    return FirebaseService.members
        .where('userId', isEqualTo: uid)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => ProjectMember.fromMap(doc.id, doc.data()))
            .toList());
  }

  Stream<ProjectMember?> streamMembershipForProject(
      {required String projectId, required String uid}) {
    final memberId = '${projectId}_$uid';
    return FirebaseService.members.doc(memberId).snapshots().map((doc) {
      if (!doc.exists || doc.data() == null) {
        return null;
      }
      return ProjectMember.fromMap(doc.id, doc.data()!);
    });
  }

  Stream<List<Project>> streamUserProjects(String uid) {
    return streamUserMemberships(uid).switchMap((memberships) {
      final ids = memberships.map((m) => m.projectId).toSet().toList();
      return streamProjectsByIds(ids);
    });
  }

  Stream<List<Project>> streamProjectsByIds(List<String> projectIds) {
    final ids = projectIds.toSet().toList();
    if (ids.isEmpty) {
      return Stream.value(const <Project>[]);
    }

    // One permission/stale-entry issue must not break the complete list.
    final streams = ids
        .map(
          (projectId) => FirebaseService.projects
              .doc(projectId)
              .snapshots()
              .map((doc) {
                if (!doc.exists || doc.data() == null) return null;
                try {
                  return Project.fromMap(doc.id, doc.data()!);
                } catch (_) {
                  return null;
                }
              })
              .onErrorReturn(null)
              .startWith(null),
        )
        .toList(growable: false);

    return CombineLatestStream.list(streams).map((items) {
      final projects = items.whereType<Project>().toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return projects;
    });
  }

  Future<String> createProject({
    required String ownerId,
    required String ownerEmail,
    required String name,
    String? description,
  }) async {
    final doc = FirebaseService.projects.doc();
    final code = await _allocateUniqueJoinCode();
    String? workgroupId;
    List<QueryDocumentSnapshot<Map<String, dynamic>>> workgroupMembers =
        const [];
    try {
      final ownerWorkgroupMembership = await FirebaseService.workgroupMembers
          .where('userId', isEqualTo: ownerId)
          .limit(1)
          .get()
          .timeout(const Duration(milliseconds: 1200));
      workgroupId = ownerWorkgroupMembership.docs.isNotEmpty
          ? ownerWorkgroupMembership.docs.first.data()['workgroupId'] as String?
          : null;
      if (workgroupId != null) {
        workgroupMembers = (await FirebaseService.workgroupMembers
                .where('workgroupId', isEqualTo: workgroupId)
                .get()
                .timeout(const Duration(milliseconds: 1200)))
            .docs;
      }
    } catch (_) {
      workgroupId = null;
      workgroupMembers = const [];
    }
    final now = FirebaseService.now();
    final batch = FirebaseService.db.batch();

    batch.set(doc, {
      'id': doc.id,
      'name': name.trim(),
      'description':
          description?.trim().isEmpty == true ? null : description?.trim(),
      'ownerId': ownerId,
      'workgroupId': workgroupId,
      'projectCode': code,
      'materialSortMode': 'input',
      'status': ProjectStatus.inProgress.value,
      'archived': false,
      'createdAt': now,
      'updatedAt': now,
    });

    final memberId = '${doc.id}_$ownerId';
    batch.set(FirebaseService.members.doc(memberId), {
      'id': memberId,
      'projectId': doc.id,
      'userId': ownerId,
      'email': ownerEmail.toLowerCase(),
      'role': ProjectRole.owner.value,
      'invitedBy': ownerId,
      'joinedAt': now,
    });

    for (final wgMember in workgroupMembers) {
      final data = wgMember.data();
      final userId = (data['userId'] as String?) ?? '';
      final email = ((data['email'] as String?) ?? '').toLowerCase();
      if (userId.isEmpty || userId == ownerId || email.isEmpty) continue;
      final projectMemberId = '${doc.id}_$userId';
      batch.set(
          FirebaseService.members.doc(projectMemberId),
          {
            'id': projectMemberId,
            'projectId': doc.id,
            'userId': userId,
            'email': email,
            'role': ProjectRole.owner.value,
            'invitedBy': ownerId,
            'joinedAt': now,
            'sourceWorkgroupId': workgroupId,
          },
          SetOptions(merge: true));
    }

    batch.set(FirebaseService.projectJoinCodes.doc(code), {
      'code': code,
      'projectId': doc.id,
      'ownerId': ownerId,
      'createdBy': ownerId,
      'createdAt': now,
      'updatedAt': now,
      'isActive': true,
    });

    await batch.commit();
    return doc.id;
  }

  Future<String> ensureProjectJoinCode({
    required String projectId,
    required String ownerId,
  }) async {
    final projectDoc = await FirebaseService.projects
        .doc(projectId)
        .get()
        .timeout(const Duration(seconds: 15));
    if (!projectDoc.exists || projectDoc.data() == null) {
      throw StateError('Projekt nicht gefunden.');
    }
    final data = projectDoc.data()!;
    final existingCode = data['projectCode'] as String?;
    if (existingCode != null && existingCode.trim().isNotEmpty) {
      return existingCode.trim().toUpperCase();
    }

    final code = await _allocateUniqueJoinCode();
    final now = FirebaseService.now();
    final batch = FirebaseService.db.batch();
    batch.update(FirebaseService.projects.doc(projectId), {
      'projectCode': code,
      'updatedAt': now,
    });
    batch.set(FirebaseService.projectJoinCodes.doc(code), {
      'code': code,
      'projectId': projectId,
      'ownerId': ownerId,
      'createdBy': FirebaseService.currentUid,
      'createdAt': now,
      'updatedAt': now,
      'isActive': true,
    });
    await batch.commit().timeout(const Duration(seconds: 15));
    return code;
  }

  Future<JoinByCodeOutcome> joinProjectByCode({
    required String code,
    required String userId,
    required String email,
  }) async {
    final normalizedCode = code.trim().toUpperCase();
    if (normalizedCode.isEmpty) {
      throw StateError('Bitte Projektcode eingeben.');
    }

    final codeDoc = await FirebaseService.projectJoinCodes
        .doc(normalizedCode)
        .get()
        .timeout(const Duration(seconds: 15));
    if (!codeDoc.exists || codeDoc.data() == null) {
      throw StateError('Projektcode ungültig.');
    }
    final data = codeDoc.data()!;
    final active = data['isActive'] as bool? ?? true;
    if (!active) {
      throw StateError('Projektcode ist nicht aktiv.');
    }
    final projectId = data['projectId'] as String? ?? '';
    if (projectId.isEmpty) {
      throw StateError('Projektcode ist fehlerhaft.');
    }

    final memberId = '${projectId}_$userId';
    final memberRef = FirebaseService.members.doc(memberId);
    final memberDoc =
        await memberRef.get().timeout(const Duration(seconds: 15));
    if (memberDoc.exists) {
      return JoinByCodeOutcome(
        result: JoinByCodeResult.alreadyMember,
        projectId: projectId,
      );
    }

    await memberRef.set({
      'id': memberId,
      'projectId': projectId,
      'userId': userId,
      'email': email.toLowerCase(),
      'role': ProjectRole.worker.value,
      'invitedBy': null,
      'joinCode': normalizedCode,
      'joinedAt': FirebaseService.now(),
    }).timeout(const Duration(seconds: 15));

    final ownerId = (data['ownerId'] as String?) ?? '';
    if (ownerId.isNotEmpty && ownerId != userId) {
      await _notificationService.createNotification(
        userId: ownerId,
        title: 'Neuer Projektbeitritt',
        message: '${email.toLowerCase()} ist per Projektcode beigetreten.',
        type: 'project_joined',
        projectId: projectId,
      );
    }

    return JoinByCodeOutcome(
      result: JoinByCodeResult.joined,
      projectId: projectId,
    );
  }

  Future<Project?> getProjectById(String projectId) async {
    try {
      final doc = await FirebaseService.projects
          .doc(projectId)
          .get()
          .timeout(const Duration(seconds: 15));
      if (!doc.exists || doc.data() == null) return null;
      return Project.fromMap(doc.id, doc.data()!);
    } catch (_) {
      try {
        final cached = await FirebaseService.projects
            .doc(projectId)
            .get(const GetOptions(source: Source.cache));
        if (!cached.exists || cached.data() == null) return null;
        return Project.fromMap(cached.id, cached.data()!);
      } catch (_) {
        return null;
      }
    }
  }

  Future<List<Project>> fetchProjectsByIds(List<String> projectIds) async {
    final ids = projectIds.toSet().toList();
    if (ids.isEmpty) return const <Project>[];

    final projects = <Project>[];
    for (final id in ids) {
      final project = await getProjectById(id);
      if (project != null) projects.add(project);
    }
    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return projects;
  }

  Future<void> updateProject({
    required String projectId,
    required String name,
    String? description,
  }) async {
    await FirebaseService.projects.doc(projectId).update({
      'name': name.trim(),
      'description':
          description?.trim().isEmpty == true ? null : description?.trim(),
      'updatedAt': FirebaseService.now(),
    });
    await _logSafe(
      projectId: projectId,
      action: 'project_updated',
      message: 'Projektstammdaten bearbeitet.',
    );
  }

  Future<void> setProjectArchived({
    required String projectId,
    required bool archived,
  }) async {
    await FirebaseService.projects.doc(projectId).update({
      'archived': archived,
      'updatedAt': FirebaseService.now(),
    });
    await _logSafe(
      projectId: projectId,
      action: 'project_archived_state',
      message: archived
          ? 'Projekt als erledigt/archiviert markiert.'
          : 'Projekt wieder als aktiv markiert.',
    );
  }

  Future<void> setMaterialSortMode({
    required String projectId,
    required String sortMode,
  }) {
    return FirebaseService.projects.doc(projectId).update({
      'materialSortMode': sortMode,
      'updatedAt': FirebaseService.now(),
    });
  }

  Future<void> setProjectStatus({
    required String projectId,
    required ProjectStatus status,
  }) async {
    await FirebaseService.projects.doc(projectId).update({
      'status': status.value,
      'updatedAt': FirebaseService.now(),
    });
    await _logSafe(
      projectId: projectId,
      action: 'project_status_changed',
      message: status == ProjectStatus.done
          ? 'Projektstatus auf Erledigt gesetzt.'
          : 'Projektstatus auf In Bearbeitung gesetzt.',
    );
  }

  int _rolePriority(ProjectRole role) {
    switch (role) {
      case ProjectRole.owner:
        return 4;
      case ProjectRole.admin:
        return 3;
      case ProjectRole.worker:
        return 2;
      case ProjectRole.viewer:
        return 1;
    }
  }

  bool _canManageRole(ProjectRole role) =>
      role == ProjectRole.owner || role == ProjectRole.admin;

  Future<MergeProjectOutcome> mergeProjectIntoTarget({
    required String sourceProjectId,
    required String targetProjectId,
    required String actorUserId,
  }) async {
    if (sourceProjectId == targetProjectId) {
      throw StateError('Quell- und Zielprojekt sind identisch.');
    }

    final sourceProjectRef = FirebaseService.projects.doc(sourceProjectId);
    final targetProjectRef = FirebaseService.projects.doc(targetProjectId);

    final sourceProjectDoc =
        await sourceProjectRef.get().timeout(const Duration(seconds: 15));
    final targetProjectDoc =
        await targetProjectRef.get().timeout(const Duration(seconds: 15));

    if (!sourceProjectDoc.exists || sourceProjectDoc.data() == null) {
      throw StateError('Quellprojekt nicht gefunden.');
    }
    if (!targetProjectDoc.exists || targetProjectDoc.data() == null) {
      throw StateError('Zielprojekt nicht gefunden.');
    }

    final targetOwnerId =
        (targetProjectDoc.data()!['ownerId'] as String?)?.trim() ?? '';
    final now = FirebaseService.now();

    final sourceMaterials = await FirebaseService.materials
        .where('projectId', isEqualTo: sourceProjectId)
        .get()
        .timeout(const Duration(seconds: 20));
    final sourceNotes = await FirebaseService.projectNotes
        .where('projectId', isEqualTo: sourceProjectId)
        .get()
        .timeout(const Duration(seconds: 20));
    final sourceWorkLogs = await FirebaseService.workLogs
        .where('projectId', isEqualTo: sourceProjectId)
        .get()
        .timeout(const Duration(seconds: 20));
    final sourcePhotos = await FirebaseService.projectPhotos
        .where('projectId', isEqualTo: sourceProjectId)
        .get()
        .timeout(const Duration(seconds: 20));
    final sourceMembers = await FirebaseService.members
        .where('projectId', isEqualTo: sourceProjectId)
        .get()
        .timeout(const Duration(seconds: 20));
    final targetMembers = await FirebaseService.members
        .where('projectId', isEqualTo: targetProjectId)
        .get()
        .timeout(const Duration(seconds: 20));
    final sourceInvitations = await FirebaseService.invitations
        .where('projectId', isEqualTo: sourceProjectId)
        .get()
        .timeout(const Duration(seconds: 20));
    final sourceJoinCodes = await FirebaseService.projectJoinCodes
        .where('projectId', isEqualTo: sourceProjectId)
        .get()
        .timeout(const Duration(seconds: 20));

    final existingTargetRoles = <String, ProjectRole>{};
    ProjectRole? actorSourceRole;
    for (final doc in sourceMembers.docs) {
      final data = doc.data();
      final userId = (data['userId'] as String?)?.trim() ?? '';
      if (userId == actorUserId) {
        actorSourceRole =
            ProjectRoleX.fromString((data['role'] as String?) ?? 'viewer');
        break;
      }
    }

    ProjectRole? actorTargetRole;
    for (final doc in targetMembers.docs) {
      final data = doc.data();
      final userId = (data['userId'] as String?)?.trim() ?? '';
      if (userId.isEmpty) continue;
      final role =
          ProjectRoleX.fromString((data['role'] as String?) ?? 'viewer');
      existingTargetRoles[userId] = role;
      if (userId == actorUserId) {
        actorTargetRole = role;
      }
    }

    if (actorSourceRole == null || actorTargetRole == null) {
      throw StateError('Deine Projektrolle konnte nicht ermittelt werden.');
    }

    final canWriteBoth =
        _rolePriority(actorSourceRole) >= _rolePriority(ProjectRole.worker) &&
            _rolePriority(actorTargetRole) >= _rolePriority(ProjectRole.worker);
    if (!canWriteBoth) {
      throw StateError(
          'Zum Zusammenführen brauchst du mindestens Worker-Rechte in beiden Projekten.');
    }
    final fullMerge =
        _canManageRole(actorSourceRole) && _canManageRole(actorTargetRole);

    WriteBatch batch = FirebaseService.db.batch();
    var pending = 0;
    Future<void> queue(void Function(WriteBatch b) op) async {
      op(batch);
      pending++;
      if (pending >= 380) {
        await batch.commit().timeout(const Duration(seconds: 20));
        batch = FirebaseService.db.batch();
        pending = 0;
      }
    }

    Future<void> copyDocs(
      QuerySnapshot<Map<String, dynamic>> snapshot,
      CollectionReference<Map<String, dynamic>> targetCollection, {
      bool forceCreatedByActor = false,
      required bool deleteSource,
    }) async {
      for (final doc in snapshot.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        final targetRef = targetCollection.doc();
        data['id'] = targetRef.id;
        data['projectId'] = targetProjectId;
        data['updatedAt'] = now;
        if (forceCreatedByActor) {
          data['createdBy'] = actorUserId;
        }
        await queue((b) => b.set(targetRef, data));
        if (deleteSource) {
          await queue((b) => b.delete(doc.reference));
        }
      }
    }

    await copyDocs(
      sourceMaterials,
      FirebaseService.materials,
      deleteSource: fullMerge,
    );
    await copyDocs(
      sourceNotes,
      FirebaseService.projectNotes,
      deleteSource: fullMerge,
    );
    await copyDocs(
      sourceWorkLogs,
      FirebaseService.workLogs,
      deleteSource: fullMerge,
    );
    await copyDocs(
      sourcePhotos,
      FirebaseService.projectPhotos,
      forceCreatedByActor: true,
      deleteSource: fullMerge,
    );

    if (fullMerge) {
      for (final sourceMember in sourceMembers.docs) {
        final data = sourceMember.data();
        final userId = (data['userId'] as String?)?.trim() ?? '';
        if (userId.isEmpty) {
          await queue((b) => b.delete(sourceMember.reference));
          continue;
        }

        var incomingRole =
            ProjectRoleX.fromString((data['role'] as String?) ?? 'viewer');
        if (incomingRole == ProjectRole.owner && userId != targetOwnerId) {
          incomingRole = ProjectRole.admin;
        }

        if (userId == targetOwnerId) {
          await queue((b) => b.delete(sourceMember.reference));
          continue;
        }

        final targetMemberId = '${targetProjectId}_$userId';
        final targetMemberRef = FirebaseService.members.doc(targetMemberId);
        final existingRole = existingTargetRoles[userId];

        if (existingRole == null) {
          final mergedMember = {
            'id': targetMemberId,
            'projectId': targetProjectId,
            'userId': userId,
            'email': (data['email'] as String?) ?? '',
            'role': incomingRole.value,
            'invitedBy': (data['invitedBy'] as String?) ?? actorUserId,
            'joinedAt': data['joinedAt'] ?? now,
          };
          await queue((b) => b.set(targetMemberRef, mergedMember));
          existingTargetRoles[userId] = incomingRole;
        } else if (_rolePriority(incomingRole) > _rolePriority(existingRole)) {
          await queue(
              (b) => b.update(targetMemberRef, {'role': incomingRole.value}));
          existingTargetRoles[userId] = incomingRole;
        }

        await queue((b) => b.delete(sourceMember.reference));
      }

      for (final invitation in sourceInvitations.docs) {
        await queue((b) => b.delete(invitation.reference));
      }

      for (final joinCode in sourceJoinCodes.docs) {
        await queue((b) => b.delete(joinCode.reference));
      }

      await queue((b) => b.delete(sourceProjectRef));
      await queue((b) => b.update(targetProjectRef, {'updatedAt': now}));
    }

    if (pending > 0) {
      await batch.commit().timeout(const Duration(seconds: 20));
    }

    return fullMerge
        ? MergeProjectOutcome.fullMerged
        : MergeProjectOutcome.copiedOnly;
  }

  Future<void> deleteProject(String projectId) async {
    final members = await FirebaseService.members
        .where('projectId', isEqualTo: projectId)
        .get()
        .timeout(const Duration(seconds: 15));
    final materials = await FirebaseService.materials
        .where('projectId', isEqualTo: projectId)
        .get()
        .timeout(const Duration(seconds: 15));
    final invitations = await FirebaseService.invitations
        .where('projectId', isEqualTo: projectId)
        .get()
        .timeout(const Duration(seconds: 15));
    final joinCodes = await FirebaseService.projectJoinCodes
        .where('projectId', isEqualTo: projectId)
        .get()
        .timeout(const Duration(seconds: 15));
    final notes = await FirebaseService.projectNotes
        .where('projectId', isEqualTo: projectId)
        .get()
        .timeout(const Duration(seconds: 15));
    final workLogs = await FirebaseService.workLogs
        .where('projectId', isEqualTo: projectId)
        .get()
        .timeout(const Duration(seconds: 15));
    final photos = await FirebaseService.projectPhotos
        .where('projectId', isEqualTo: projectId)
        .get()
        .timeout(const Duration(seconds: 15));

    // Delete storage files first (best effort), but keep shared files that are
    // still referenced by photos in other projects (e.g. after merge-copy).
    final uniquePaths = <String>{
      for (final doc in photos.docs)
        ((doc.data()['storagePath'] as String?) ?? '').trim(),
    }..removeWhere((p) => p.isEmpty);

    for (final storagePath in uniquePaths) {
      final sharedOutsideProject = await _isStoragePathReferencedOutsideProject(
        projectId: projectId,
        storagePath: storagePath,
      );
      if (sharedOutsideProject) continue;
      try {
        await FirebaseService.storage.ref().child(storagePath).delete().timeout(
              const Duration(seconds: 15),
            );
      } catch (_) {
        // If file is already missing or cannot be removed now, continue with doc cleanup.
      }
    }

    final refs = <DocumentReference<Map<String, dynamic>>>[
      FirebaseService.projects.doc(projectId),
      ...members.docs.map((d) => d.reference),
      ...materials.docs.map((d) => d.reference),
      ...invitations.docs.map((d) => d.reference),
      ...joinCodes.docs.map((d) => d.reference),
      ...notes.docs.map((d) => d.reference),
      ...workLogs.docs.map((d) => d.reference),
      ...photos.docs.map((d) => d.reference),
    ];

    await _deleteRefsInChunks(refs);
  }

  Future<bool> _isStoragePathReferencedOutsideProject({
    required String projectId,
    required String storagePath,
  }) async {
    try {
      final snapshot = await FirebaseService.projectPhotos
          .where('storagePath', isEqualTo: storagePath)
          .get()
          .timeout(const Duration(seconds: 15));
      for (final doc in snapshot.docs) {
        final docProjectId = (doc.data()['projectId'] as String?) ?? '';
        if (docProjectId.isNotEmpty && docProjectId != projectId) {
          return true;
        }
      }
      return false;
    } catch (_) {
      // If we cannot verify cross-project usage (e.g. permission-denied on
      // global storagePath query), keep the file and continue deleting docs.
      // This prevents project-delete from failing due to a photo cleanup check.
      return true;
    }
  }

  Future<void> _deleteRefsInChunks(
    List<DocumentReference<Map<String, dynamic>>> refs,
  ) async {
    if (refs.isEmpty) return;
    const chunkSize = 450; // Keep safe distance to Firestore batch limit (500).
    for (var i = 0; i < refs.length; i += chunkSize) {
      final end = (i + chunkSize > refs.length) ? refs.length : i + chunkSize;
      final batch = FirebaseService.db.batch();
      for (final ref in refs.sublist(i, end)) {
        batch.delete(ref);
      }
      await batch.commit().timeout(const Duration(seconds: 20));
    }
  }

  Stream<List<ProjectMember>> streamMembers(String projectId) {
    return FirebaseService.members
        .where('projectId', isEqualTo: projectId)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => ProjectMember.fromMap(doc.id, doc.data()))
            .toList()
          ..sort((a, b) => a.email.compareTo(b.email)));
  }

  Future<void> updateMemberRole({
    required String projectId,
    required String userId,
    required ProjectRole role,
  }) {
    final memberId = '${projectId}_$userId';
    return FirebaseService.members.doc(memberId).update({'role': role.value});
  }

  Future<void> removeMember(
      {required String projectId, required String userId}) async {
    final actorUid = FirebaseService.auth.currentUser?.uid;
    final actorEmail =
        (FirebaseService.auth.currentUser?.email ?? '').trim().toLowerCase();
    final projectDoc = await FirebaseService.projects
        .doc(projectId)
        .get()
        .timeout(const Duration(seconds: 15));
    final projectData = projectDoc.data();
    final ownerId = (projectData?['ownerId'] as String?) ?? '';

    if (actorUid == userId) {
      if (ownerId.isNotEmpty && ownerId != actorUid) {
        await _notificationService.createNotification(
          userId: ownerId,
          title: 'Mitglied hat Projekt verlassen',
          message:
              '${actorEmail.isEmpty ? 'Ein Mitglied' : actorEmail} hat das Projekt verlassen.',
          type: 'project_left',
          projectId: projectId,
        );
      }
    } else {
      await _notificationService.createNotification(
        userId: userId,
        title: 'Aus Projekt entfernt',
        message: 'Du wurdest aus einem Projekt entfernt.',
        type: 'project_removed',
        projectId: projectId,
      );
    }

    final memberId = '${projectId}_$userId';
    await FirebaseService.members.doc(memberId).delete();
  }

  Future<void> promoteSelfToOwnerForWorkgroupProjects({
    required String userId,
  }) async {
    final memberships = await FirebaseService.members
        .where('userId', isEqualTo: userId)
        .get()
        .timeout(const Duration(seconds: 15));

    for (final memberDoc in memberships.docs) {
      final data = memberDoc.data();
      final role = (data['role'] as String? ?? '').toLowerCase();
      if (role == ProjectRole.owner.value) continue;
      final projectId = data['projectId'] as String? ?? '';
      if (projectId.isEmpty) continue;

      final project = await FirebaseService.projects
          .doc(projectId)
          .get()
          .timeout(const Duration(seconds: 15));
      final projectData = project.data();
      final workgroupId = projectData?['workgroupId'] as String?;
      if (workgroupId == null || workgroupId.isEmpty) continue;

      final wgMemberId = '${workgroupId}_$userId';
      final wgMembership =
          await FirebaseService.workgroupMembers.doc(wgMemberId).get().timeout(
                const Duration(seconds: 15),
              );
      if (!wgMembership.exists) continue;

      await memberDoc.reference
          .update({'role': ProjectRole.owner.value}).timeout(
              const Duration(seconds: 15));
    }
  }
}
