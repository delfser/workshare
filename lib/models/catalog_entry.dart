class CatalogEntry {
  const CatalogEntry({
    required this.id,
    required this.name,
    required this.nameLower,
    required this.unit,
    this.barcode,
    this.category,
    required this.createdBy,
    this.workgroupId,
    this.companyId,
    required this.isActive,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String nameLower;
  final String unit;
  final String? barcode;
  final String? category;
  final String createdBy;
  final String? workgroupId;
  final String? companyId;
  final bool isActive;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory CatalogEntry.fromMap(String id, Map<String, dynamic> map) {
    return CatalogEntry(
      id: id,
      name: map['name'] as String? ?? '',
      nameLower: map['nameLower'] as String? ?? '',
      unit: map['unit'] as String? ?? '',
      barcode: map['barcode'] as String?,
      category: map['category'] as String?,
      createdBy: map['createdBy'] as String? ?? '',
      workgroupId: map['workgroupId'] as String?,
      companyId: map['companyId'] as String?,
      isActive: map['isActive'] as bool? ?? true,
      createdAt: (map['createdAt'] as dynamic).toDate() as DateTime,
      updatedAt: (map['updatedAt'] as dynamic).toDate() as DateTime,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'nameLower': nameLower,
      'unit': unit,
      'barcode': barcode,
      'category': category,
      'createdBy': createdBy,
      'workgroupId': workgroupId,
      'companyId': companyId,
      'isActive': isActive,
      'createdAt': createdAt,
      'updatedAt': updatedAt,
    };
  }
}
