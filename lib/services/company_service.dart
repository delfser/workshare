import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:rxdart/rxdart.dart';

import '../models/company.dart';
import '../models/company_member.dart';
import '../models/enums.dart';
import 'firebase_service.dart';

class CompanyService {
  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  final _random = Random.secure();

  String _newCode([int length = 6]) {
    return List.generate(
      length,
      (_) => _alphabet[_random.nextInt(_alphabet.length)],
    ).join();
  }

  Future<String> _allocateCode() async {
    for (var i = 0; i < 20; i++) {
      final code = _newCode();
      final doc = await FirebaseService.companyJoinCodes.doc(code).get();
      if (!doc.exists) return code;
    }
    throw StateError('Kein freier Company-Code verfuegbar.');
  }

  Future<void> _ensureSingleCompanyMembership({
    required String userId,
    String? allowCompanyId,
  }) async {
    final memberships = await FirebaseService.companyMembers
        .where('userId', isEqualTo: userId)
        .get()
        .timeout(const Duration(seconds: 15));
    final existingIds = memberships.docs
        .map((d) => (d.data()['companyId'] as String?) ?? '')
        .where((id) => id.isNotEmpty)
        .toSet();
    if (allowCompanyId != null && allowCompanyId.isNotEmpty) {
      existingIds.remove(allowCompanyId);
    }
    if (existingIds.isNotEmpty) {
      throw StateError(
          'Du kannst nur in einer Company sein. Bitte zuerst die bestehende Company verlassen.');
    }
  }

  Future<void> _attachPersonalCatalogToCompany({
    required String userId,
    required String companyId,
  }) async {
    final sourceSnapshot = await FirebaseService.catalog
        .where('createdBy', isEqualTo: userId)
        .get()
        .timeout(const Duration(seconds: 20));

    if (sourceSnapshot.docs.isEmpty) return;

    final companySnapshot = await FirebaseService.catalog
        .where('companyId', isEqualTo: companyId)
        .get()
        .timeout(const Duration(seconds: 20));

    String signatureOf(Map<String, dynamic> data) {
      final name = ((data['nameLower'] as String?) ?? '').trim().toLowerCase();
      final unit = ((data['unit'] as String?) ?? '').trim().toLowerCase();
      return '$name|$unit';
    }

    final existingSignatures = <String>{
      for (final doc in companySnapshot.docs)
        if (signatureOf(doc.data()).replaceAll('|', '').isNotEmpty)
          signatureOf(doc.data()),
    };

    WriteBatch batch = FirebaseService.db.batch();
    var pending = 0;
    final now = FirebaseService.now();

    for (final doc in sourceSnapshot.docs) {
      final data = doc.data();
      final currentCompanyId = (data['companyId'] as String?)?.trim();
      if (currentCompanyId == companyId) {
        continue;
      }

      final rawName = (data['name'] as String?)?.trim() ?? '';
      final name = rawName.isEmpty ? 'Unbenannt' : rawName;
      final unit = ((data['unit'] as String?) ?? '').trim().toLowerCase();
      if (unit.isEmpty) {
        continue;
      }
      final signature = '${name.toLowerCase()}|$unit';
      if (existingSignatures.contains(signature)) {
        continue;
      }

      final targetRef = FirebaseService.catalog.doc();
      final createdAt = data['createdAt'];
      final createdAtValue = createdAt is Timestamp ? createdAt : now;

      batch.set(targetRef, {
        'id': targetRef.id,
        'name': name,
        'nameLower': name.toLowerCase(),
        'unit': unit,
        'barcode': (data['barcode'] as String?)?.trim().isEmpty == true
            ? null
            : (data['barcode'] as String?),
        'category': (data['category'] as String?)?.trim().isEmpty == true
            ? null
            : (data['category'] as String?),
        'createdBy': userId,
        'workgroupId': null,
        'companyId': companyId,
        'isActive': (data['isActive'] as bool?) ?? true,
        'createdAt': createdAtValue,
        'updatedAt': now,
      });
      existingSignatures.add(signature);
      pending++;
      if (pending >= 400) {
        await batch.commit().timeout(const Duration(seconds: 20));
        batch = FirebaseService.db.batch();
        pending = 0;
      }
    }

    if (pending > 0) {
      await batch.commit().timeout(const Duration(seconds: 20));
    }

    await _dedupeCompanyCatalog(companyId);
  }

  Future<void> _dedupeCompanyCatalog(String companyId) async {
    final snapshot = await FirebaseService.catalog
        .where('companyId', isEqualTo: companyId)
        .get()
        .timeout(const Duration(seconds: 20));
    if (snapshot.docs.isEmpty) return;

    String signatureOf(Map<String, dynamic> data) {
      final name = ((data['nameLower'] as String?) ?? '').trim().toLowerCase();
      final unit = ((data['unit'] as String?) ?? '').trim().toLowerCase();
      return '$name|$unit';
    }

    Timestamp createdAtOf(Map<String, dynamic> data) {
      final value = data['createdAt'];
      return value is Timestamp ? value : FirebaseService.now();
    }

    final grouped = <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
    for (final doc in snapshot.docs) {
      final signature = signatureOf(doc.data());
      if (signature.replaceAll('|', '').isEmpty) continue;
      grouped.putIfAbsent(signature, () => <QueryDocumentSnapshot<Map<String, dynamic>>>[]).add(doc);
    }

    final refsToDelete = <DocumentReference<Map<String, dynamic>>>[];
    for (final docs in grouped.values) {
      if (docs.length <= 1) continue;
      docs.sort((a, b) => createdAtOf(a.data()).compareTo(createdAtOf(b.data())));
      for (var i = 1; i < docs.length; i++) {
        refsToDelete.add(docs[i].reference);
      }
    }

    if (refsToDelete.isEmpty) return;

    WriteBatch batch = FirebaseService.db.batch();
    var pending = 0;
    for (final ref in refsToDelete) {
      batch.delete(ref);
      pending++;
      if (pending >= 400) {
        await batch.commit().timeout(const Duration(seconds: 20));
        batch = FirebaseService.db.batch();
        pending = 0;
      }
    }
    if (pending > 0) {
      await batch.commit().timeout(const Duration(seconds: 20));
    }
  }

  Future<void> migrateCurrentUserCatalogToCompany({
    required String userId,
    required String companyId,
  }) async {
    await _attachPersonalCatalogToCompany(userId: userId, companyId: companyId);
    await _dedupeCompanyCatalog(companyId);
  }

  Stream<List<CompanyMember>> streamUserMemberships(String uid) {
    return FirebaseService.companyMembers
        .where('userId', isEqualTo: uid)
        .snapshots()
        .map((s) => s.docs
            .map((d) => CompanyMember.fromMap(d.id, d.data()))
            .toList());
  }

  Stream<List<Company>> streamUserCompanies(String uid) {
    return streamUserMemberships(uid).switchMap((memberships) {
      final ids = memberships.map((m) => m.companyId).toSet().toList();
      return streamCompaniesByIds(ids);
    });
  }

  Stream<List<Company>> streamCompaniesByIds(List<String> companyIds) {
    final ids = companyIds.toSet().toList();
    if (ids.isEmpty) return Stream.value(const <Company>[]);

    final streams = <Stream<List<Company>>>[];
    for (var i = 0; i < ids.length; i += 30) {
      final chunk = ids.sublist(i, i + 30 > ids.length ? ids.length : i + 30);
      streams.add(
        FirebaseService.companies
            .where(FieldPath.documentId, whereIn: chunk)
            .snapshots()
            .map((snapshot) => snapshot.docs
                .map((doc) => Company.fromMap(doc.id, doc.data()))
                .toList()),
      );
    }

    return CombineLatestStream.list(streams).map((chunks) {
      final all = chunks.expand((e) => e).toList();
      all.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return all;
    });
  }

  Stream<List<CompanyMember>> streamMembers(String companyId) {
    return FirebaseService.companyMembers
        .where('companyId', isEqualTo: companyId)
        .snapshots()
        .map((s) {
      final members =
          s.docs.map((d) => CompanyMember.fromMap(d.id, d.data())).toList();
      members
          .sort((a, b) => a.email.toLowerCase().compareTo(b.email.toLowerCase()));
      return members;
    });
  }

  Future<void> createCompany({
    required String ownerId,
    required String ownerEmail,
    required String name,
  }) async {
    await _ensureSingleCompanyMembership(userId: ownerId);
    final companyRef = FirebaseService.companies.doc();
    final code = await _allocateCode();
    final now = FirebaseService.now();
    final batch = FirebaseService.db.batch();

    batch.set(companyRef, {
      'id': companyRef.id,
      'name': name.trim(),
      'nameLower': name.trim().toLowerCase(),
      'ownerId': ownerId,
      'joinCode': code,
      'createdAt': now,
      'updatedAt': now,
    });

    final memberId = '${companyRef.id}_$ownerId';
    batch.set(FirebaseService.companyMembers.doc(memberId), {
      'id': memberId,
      'companyId': companyRef.id,
      'userId': ownerId,
      'email': ownerEmail.toLowerCase(),
      'role': CompanyRole.company_owner.value,
      'joinedAt': now,
    });

    batch.set(FirebaseService.companyJoinCodes.doc(code), {
      'code': code,
      'companyId': companyRef.id,
      'ownerId': ownerId,
      'isActive': true,
      'createdAt': now,
      'updatedAt': now,
    });

    await batch.commit().timeout(const Duration(seconds: 15));
    await _attachPersonalCatalogToCompany(
      userId: ownerId,
      companyId: companyRef.id,
    );
  }

  Future<void> joinByCode({
    required String code,
    required String userId,
    required String email,
  }) async {
    final normalized = code.trim().toUpperCase();
    if (normalized.isEmpty) throw StateError('Bitte Company-Code eingeben.');

    final codeDoc = await FirebaseService.companyJoinCodes.doc(normalized).get();
    if (!codeDoc.exists || codeDoc.data() == null) {
      throw StateError('Company-Code ungueltig.');
    }
    final codeData = codeDoc.data()!;
    final active = codeData['isActive'] as bool? ?? true;
    if (!active) throw StateError('Company-Code ist nicht aktiv.');
    final companyId = codeData['companyId'] as String? ?? '';
    if (companyId.isEmpty) throw StateError('Company-Code ist fehlerhaft.');

    await _ensureSingleCompanyMembership(
      userId: userId,
      allowCompanyId: companyId,
    );

    final memberId = '${companyId}_$userId';
    final memberRef = FirebaseService.companyMembers.doc(memberId);
    final existing = await memberRef.get();
    if (existing.exists) return;

    await memberRef.set({
      'id': memberId,
      'companyId': companyId,
      'userId': userId,
      'email': email.toLowerCase(),
      'role': CompanyRole.company_member.value,
      'joinCode': normalized,
      'joinedAt': FirebaseService.now(),
    }).timeout(const Duration(seconds: 15));

    await _attachPersonalCatalogToCompany(
      userId: userId,
      companyId: companyId,
    );
  }

  Future<void> leaveCompany({
    required String companyId,
    required String userId,
  }) async {
    final memberId = '${companyId}_$userId';
    final memberDoc = await FirebaseService.companyMembers.doc(memberId).get();
    if (!memberDoc.exists) return;
    final role = (memberDoc.data()?['role'] as String?) ?? '';
    if (role == CompanyRole.company_owner.value) {
      throw StateError('Owner kann die Company nicht verlassen.');
    }
    await FirebaseService.companyMembers
        .doc(memberId)
        .delete()
        .timeout(const Duration(seconds: 15));
  }

  Future<void> removeMember({
    required String companyId,
    required String userId,
  }) async {
    final memberId = '${companyId}_$userId';
    final memberDoc = await FirebaseService.companyMembers.doc(memberId).get();
    if (!memberDoc.exists || memberDoc.data() == null) return;
    final role = (memberDoc.data()!['role'] as String?) ?? '';
    if (role == CompanyRole.company_owner.value) {
      throw StateError('Owner kann nicht entfernt werden.');
    }
    await FirebaseService.companyMembers
        .doc(memberId)
        .delete()
        .timeout(const Duration(seconds: 15));
  }

  Future<void> deleteCompany(String companyId) async {
    final members = await FirebaseService.companyMembers
        .where('companyId', isEqualTo: companyId)
        .get()
        .timeout(const Duration(seconds: 15));
    final codes = await FirebaseService.companyJoinCodes
        .where('companyId', isEqualTo: companyId)
        .get()
        .timeout(const Duration(seconds: 15));

    final batch = FirebaseService.db.batch();
    batch.delete(FirebaseService.companies.doc(companyId));
    for (final doc in members.docs) {
      batch.delete(doc.reference);
    }
    for (final doc in codes.docs) {
      batch.delete(doc.reference);
    }
    await batch.commit().timeout(const Duration(seconds: 15));
  }
}
