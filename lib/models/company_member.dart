import 'enums.dart';

class CompanyMember {
  const CompanyMember({
    required this.id,
    required this.companyId,
    required this.userId,
    required this.email,
    required this.role,
    required this.joinedAt,
  });

  final String id;
  final String companyId;
  final String userId;
  final String email;
  final CompanyRole role;
  final DateTime joinedAt;

  factory CompanyMember.fromMap(String id, Map<String, dynamic> map) {
    return CompanyMember(
      id: id,
      companyId: map['companyId'] as String? ?? '',
      userId: map['userId'] as String? ?? '',
      email: map['email'] as String? ?? '',
      role: CompanyRoleX.fromString(
          map['role'] as String? ?? CompanyRole.company_member.value),
      joinedAt: (map['joinedAt'] as dynamic).toDate() as DateTime,
    );
  }
}

