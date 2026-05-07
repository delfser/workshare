import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:rxdart/rxdart.dart';

import '../data/sample_catalog_entries.dart';
import '../models/catalog_entry.dart';
import 'firebase_service.dart';

class SampleCatalogImportResult {
  const SampleCatalogImportResult({
    required this.inserted,
    required this.skipped,
  });

  final int inserted;
  final int skipped;
}

class SampleCatalogUnloadResult {
  const SampleCatalogUnloadResult({
    required this.removed,
  });

  final int removed;
}

class CatalogService {
  String? normalizeBarcode(String? value) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    return trimmed.replaceAll(RegExp(r'\s+'), '').toUpperCase();
  }

  Set<String> _sampleKeys() {
    return {
      for (final e in sampleCatalogEntries)
        '${e.name.trim().toLowerCase()}|${e.unit.trim().toLowerCase()}',
    };
  }

  bool _isPermissionDenied(Object error) {
    return error is FirebaseException && error.code == 'permission-denied';
  }

  Stream<String?> _streamDefaultCompanyIdForUser(String userId) {
    return FirebaseService.companyMembers
        .where('userId', isEqualTo: userId)
        .limit(1)
        .snapshots()
        .map((snapshot) {
      if (snapshot.docs.isEmpty) return null;
      final id = (snapshot.docs.first.data()['companyId'] as String?) ?? '';
      return id.trim().isEmpty ? null : id.trim();
    }).onErrorReturn(null);
  }

  Stream<List<CatalogEntry>> streamCatalogForUser(String userId) {
    final personalStream = FirebaseService.catalog
        .where('isActive', isEqualTo: true)
        .where('createdBy', isEqualTo: userId)
        .where('workgroupId', isEqualTo: null)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => CatalogEntry.fromMap(doc.id, doc.data()))
            .toList())
        .onErrorReturn(const <CatalogEntry>[]);

    final workgroupIdsStream = FirebaseService.workgroupMembers
        .where('userId', isEqualTo: userId)
        .snapshots()
        .map(
          (s) => s.docs
              .map((d) => (d.data()['workgroupId'] as String?) ?? '')
              .where((id) => id.isNotEmpty)
              .toSet()
              .toList(),
        )
        .onErrorReturn(const <String>[]);

    return CombineLatestStream.combine3<List<CatalogEntry>, List<String>, String?,
        ({
          List<CatalogEntry> personal,
          List<String> workgroupIds,
          String? companyId,
        })>(
      personalStream,
      workgroupIdsStream,
      _streamDefaultCompanyIdForUser(userId),
      (personal, workgroupIds, companyId) => (
        personal: personal,
        workgroupIds: workgroupIds,
        companyId: companyId,
      ),
    ).switchMap((data) {
      if (data.workgroupIds.isEmpty && data.companyId == null) {
        final sorted = [...data.personal]
          ..sort((a, b) => a.nameLower.compareTo(b.nameLower));
        return Stream.value(sorted);
      }

      final streams = <Stream<List<CatalogEntry>>>[];
      for (var i = 0; i < data.workgroupIds.length; i += 10) {
        final chunk = data.workgroupIds.sublist(
          i,
          i + 10 > data.workgroupIds.length ? data.workgroupIds.length : i + 10,
        );
        streams.add(
          FirebaseService.catalog
              .where('isActive', isEqualTo: true)
              .where('workgroupId', whereIn: chunk)
              .snapshots()
              .map((snapshot) => snapshot.docs
                  .map((doc) => CatalogEntry.fromMap(doc.id, doc.data()))
                  .toList())
              .onErrorReturn(const <CatalogEntry>[]),
        );
      }

      final companyId = data.companyId;
      if (companyId != null && companyId.isNotEmpty) {
        streams.add(
          FirebaseService.catalog
              .where('isActive', isEqualTo: true)
              .where('companyId', isEqualTo: companyId)
              .snapshots()
              .map((snapshot) => snapshot.docs
                  .map((doc) => CatalogEntry.fromMap(doc.id, doc.data()))
                  .toList())
              .onErrorReturn(const <CatalogEntry>[]),
        );
      }

      return CombineLatestStream.list(streams).map((chunks) {
        final merged = <String, CatalogEntry>{};
        for (final entry in data.personal) {
          merged[entry.id] = entry;
        }
        for (final list in chunks) {
          for (final entry in list) {
            merged[entry.id] = entry;
          }
        }
        final all = merged.values.toList()
          ..sort((a, b) => a.nameLower.compareTo(b.nameLower));
        return all;
      });
    });
  }

  Future<List<CatalogEntry>> searchByPrefixForProject({
    required String prefix,
    required String userId,
    String? projectWorkgroupId,
  }) async {
    final normalized = prefix.trim().toLowerCase();
    if (normalized.isEmpty) {
      return <CatalogEntry>[];
    }

    final personalSnapshot = await FirebaseService.catalog
        .where('isActive', isEqualTo: true)
        .where('createdBy', isEqualTo: userId)
        .where('workgroupId', isEqualTo: null)
        .limit(100)
        .get()
        .timeout(const Duration(seconds: 12));

    final merged = <String, CatalogEntry>{
      for (final doc in personalSnapshot.docs)
        doc.id: CatalogEntry.fromMap(doc.id, doc.data()),
    };

    if (projectWorkgroupId != null && projectWorkgroupId.isNotEmpty) {
      try {
        final workgroupSnapshot = await FirebaseService.catalog
            .where('isActive', isEqualTo: true)
            .where('workgroupId', isEqualTo: projectWorkgroupId)
            .limit(150)
            .get()
            .timeout(const Duration(seconds: 12));
        for (final doc in workgroupSnapshot.docs) {
          merged[doc.id] = CatalogEntry.fromMap(doc.id, doc.data());
        }
      } catch (e) {
        if (!_isPermissionDenied(e)) rethrow;
      }
    }

    final companyId = await getDefaultCompanyIdForUser(userId);
    if (companyId != null && companyId.isNotEmpty) {
      try {
        final companySnapshot = await FirebaseService.catalog
            .where('isActive', isEqualTo: true)
            .where('companyId', isEqualTo: companyId)
            .limit(250)
            .get()
            .timeout(const Duration(seconds: 12));
        for (final doc in companySnapshot.docs) {
          merged[doc.id] = CatalogEntry.fromMap(doc.id, doc.data());
        }
      } catch (e) {
        if (!_isPermissionDenied(e)) rethrow;
      }
    }

    final filtered = merged.values.where((e) {
      final key =
          (e.nameLower.isNotEmpty ? e.nameLower : e.name.trim().toLowerCase());
      return key.startsWith(normalized);
    }).toList()
      ..sort((a, b) {
        final aKey = (a.nameLower.isNotEmpty
            ? a.nameLower
            : a.name.trim().toLowerCase());
        final bKey = (b.nameLower.isNotEmpty
            ? b.nameLower
            : b.name.trim().toLowerCase());
        return aKey.compareTo(bKey);
      });

    return filtered.take(10).toList();
  }

  Future<CatalogEntry?> findByBarcodeForProject({
    required String barcode,
    required String userId,
    String? projectWorkgroupId,
  }) async {
    final normalized = normalizeBarcode(barcode);
    if (normalized == null) return null;

    final personalSnapshot = await FirebaseService.catalog
        .where('isActive', isEqualTo: true)
        .where('createdBy', isEqualTo: userId)
        .where('workgroupId', isEqualTo: null)
        .limit(200)
        .get()
        .timeout(const Duration(seconds: 12));

    final merged = <CatalogEntry>[
      for (final doc in personalSnapshot.docs) CatalogEntry.fromMap(doc.id, doc.data()),
    ];

    if (projectWorkgroupId != null && projectWorkgroupId.isNotEmpty) {
      try {
        final workgroupSnapshot = await FirebaseService.catalog
            .where('isActive', isEqualTo: true)
            .where('workgroupId', isEqualTo: projectWorkgroupId)
            .limit(250)
            .get()
            .timeout(const Duration(seconds: 12));
        merged.addAll(
          workgroupSnapshot.docs
              .map((doc) => CatalogEntry.fromMap(doc.id, doc.data())),
        );
      } catch (e) {
        if (!_isPermissionDenied(e)) rethrow;
      }
    }

    final companyId = await getDefaultCompanyIdForUser(userId);
    if (companyId != null && companyId.isNotEmpty) {
      try {
        final companySnapshot = await FirebaseService.catalog
            .where('isActive', isEqualTo: true)
            .where('companyId', isEqualTo: companyId)
            .limit(250)
            .get()
            .timeout(const Duration(seconds: 12));
        merged.addAll(
          companySnapshot.docs
              .map((doc) => CatalogEntry.fromMap(doc.id, doc.data())),
        );
      } catch (e) {
        if (!_isPermissionDenied(e)) rethrow;
      }
    }

    for (final entry in merged) {
      if (normalizeBarcode(entry.barcode) == normalized) {
        return entry;
      }
    }
    return null;
  }

  Future<String?> getDefaultWorkgroupIdForUser(String userId) async {
    try {
      final membership = await FirebaseService.workgroupMembers
          .where('userId', isEqualTo: userId)
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 12));
      if (membership.docs.isEmpty) return null;
      return membership.docs.first.data()['workgroupId'] as String?;
    } catch (_) {
      try {
        final membership = await FirebaseService.workgroupMembers
            .where('userId', isEqualTo: userId)
            .limit(1)
            .get(const GetOptions(source: Source.cache));
        if (membership.docs.isEmpty) return null;
        return membership.docs.first.data()['workgroupId'] as String?;
      } catch (_) {
        return null;
      }
    }
  }

  Future<String?> getDefaultCompanyIdForUser(String userId) async {
    try {
      final membership = await FirebaseService.companyMembers
          .where('userId', isEqualTo: userId)
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 12));
      if (membership.docs.isEmpty) return null;
      return membership.docs.first.data()['companyId'] as String?;
    } catch (_) {
      try {
        final membership = await FirebaseService.companyMembers
            .where('userId', isEqualTo: userId)
            .limit(1)
            .get(const GetOptions(source: Source.cache));
        if (membership.docs.isEmpty) return null;
        return membership.docs.first.data()['companyId'] as String?;
      } catch (_) {
        return null;
      }
    }
  }

  Future<void> createEntry({
    required String name,
    required String unit,
    String? barcode,
    String? category,
    required String createdBy,
    String? workgroupId,
    String? companyId,
  }) async {
    final doc = FirebaseService.catalog.doc();
    final now = FirebaseService.now();
    await doc.set({
      'id': doc.id,
      'name': name.trim(),
      'nameLower': name.trim().toLowerCase(),
      'unit': unit.trim(),
      'barcode': normalizeBarcode(barcode),
      'category': category?.trim().isEmpty == true ? null : category?.trim(),
      'createdBy': createdBy,
      'workgroupId': (workgroupId == null || workgroupId.trim().isEmpty)
          ? null
          : workgroupId.trim(),
      'companyId': (companyId == null || companyId.trim().isEmpty)
          ? null
          : companyId.trim(),
      'isActive': true,
      'createdAt': now,
      'updatedAt': now,
    });
  }

  Future<void> updateEntry({
    required String entryId,
    required String name,
    required String unit,
    String? barcode,
    String? category,
    String? companyId,
    required bool isActive,
  }) {
    return FirebaseService.catalog.doc(entryId).update({
      'name': name.trim(),
      'nameLower': name.trim().toLowerCase(),
      'unit': unit.trim(),
      'barcode': normalizeBarcode(barcode),
      'category': category?.trim().isEmpty == true ? null : category?.trim(),
      'companyId': (companyId == null || companyId.trim().isEmpty)
          ? null
          : companyId.trim(),
      'isActive': isActive,
      'updatedAt': FirebaseService.now(),
    });
  }

  Future<void> deleteEntry(String entryId) {
    return FirebaseService.catalog.doc(entryId).delete();
  }

  Future<SampleCatalogImportResult> importFixedSampleCatalog({
    required String userId,
  }) async {
    final companyId = await getDefaultCompanyIdForUser(userId);
    final existingSnapshot = await FirebaseService.catalog
        .where('createdBy', isEqualTo: userId)
        .where('workgroupId', isEqualTo: null)
        .get()
        .timeout(const Duration(seconds: 15));

    final existingKeys = <String>{
      for (final doc in existingSnapshot.docs)
        '${((doc.data()['nameLower'] as String?) ?? '').trim()}|${((doc.data()['unit'] as String?) ?? '').trim().toLowerCase()}',
    };

    var inserted = 0;
    var skipped = 0;
    final now = FirebaseService.now();
    WriteBatch batch = FirebaseService.db.batch();
    var pendingInBatch = 0;

    for (final entry in sampleCatalogEntries) {
      final name = entry.name.trim();
      final nameLower = name.toLowerCase();
      final unit = entry.unit.trim().toLowerCase();
      final key = '$nameLower|$unit';

      if (name.isEmpty || unit.isEmpty || existingKeys.contains(key)) {
        skipped++;
        continue;
      }

      final doc = FirebaseService.catalog.doc();
      batch.set(doc, {
        'id': doc.id,
        'name': name,
        'nameLower': nameLower,
        'unit': unit,
        'category': entry.category?.trim().isEmpty == true
            ? null
            : entry.category?.trim(),
        'createdBy': userId,
        'workgroupId': null,
        'companyId': companyId,
        'isActive': true,
        'createdAt': now,
        'updatedAt': now,
      });
      existingKeys.add(key);
      inserted++;
      pendingInBatch++;

      if (pendingInBatch >= 450) {
        await batch.commit().timeout(const Duration(seconds: 15));
        batch = FirebaseService.db.batch();
        pendingInBatch = 0;
      }
    }

    if (pendingInBatch > 0) {
      await batch.commit().timeout(const Duration(seconds: 15));
    }

    return SampleCatalogImportResult(inserted: inserted, skipped: skipped);
  }

  Future<SampleCatalogUnloadResult> unloadFixedSampleCatalog({
    required String userId,
  }) async {
    final sampleKeys = _sampleKeys();
    final snapshot = await FirebaseService.catalog
        .where('createdBy', isEqualTo: userId)
        .where('workgroupId', isEqualTo: null)
        .get()
        .timeout(const Duration(seconds: 15));

    final docsToDelete = snapshot.docs.where((doc) {
      final data = doc.data();
      final nameLower = ((data['nameLower'] as String?) ?? '').trim();
      final unitLower = ((data['unit'] as String?) ?? '').trim().toLowerCase();
      return sampleKeys.contains('$nameLower|$unitLower');
    }).toList();

    if (docsToDelete.isEmpty) {
      return const SampleCatalogUnloadResult(removed: 0);
    }

    WriteBatch batch = FirebaseService.db.batch();
    var pending = 0;
    var removed = 0;

    for (final doc in docsToDelete) {
      batch.delete(doc.reference);
      pending++;
      removed++;
      if (pending >= 450) {
        await batch.commit().timeout(const Duration(seconds: 15));
        batch = FirebaseService.db.batch();
        pending = 0;
      }
    }

    if (pending > 0) {
      await batch.commit().timeout(const Duration(seconds: 15));
    }

    return SampleCatalogUnloadResult(removed: removed);
  }
}
