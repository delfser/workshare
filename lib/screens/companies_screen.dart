import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/company_member.dart';
import '../models/enums.dart';
import '../providers/auth_provider.dart';
import '../services/company_service.dart';
import '../utils/app_notice.dart';
import '../utils/error_mapper.dart';

class CompaniesScreen extends StatefulWidget {
  const CompaniesScreen({super.key});

  @override
  State<CompaniesScreen> createState() => _CompaniesScreenState();
}

class _CompaniesScreenState extends State<CompaniesScreen> {
  final _service = CompanyService();

  Future<void> _createCompany(String ownerId, String ownerEmail) async {
    var value = '';
    try {
      final name = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Company erstellen'),
          content: TextField(
            onChanged: (v) => value = v,
            decoration: const InputDecoration(labelText: 'Name'),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Abbrechen')),
            FilledButton(
                onPressed: () => Navigator.pop(context, value.trim()),
                child: const Text('Erstellen')),
          ],
        ),
      );
      if (name == null || name.trim().isEmpty) return;
      await _service.createCompany(
        ownerId: ownerId,
        ownerEmail: ownerEmail,
        name: name,
      );
      if (!mounted) return;
      showAppNotice(context, 'Company erstellt.', type: AppNoticeType.success);
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        friendlyErrorMessage(
          e,
          fallback: 'Company konnte nicht erstellt werden.',
        ),
        type: AppNoticeType.error,
      );
    }
  }

  Future<void> _joinByCode(String userId, String email) async {
    var value = '';
    try {
      final code = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Company beitreten'),
          content: TextField(
            onChanged: (v) => value = v,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'Company-Code'),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Abbrechen')),
            FilledButton(
                onPressed: () => Navigator.pop(context, value.trim()),
                child: const Text('Beitreten')),
          ],
        ),
      );
      if (code == null || code.trim().isEmpty) return;
      await _service.joinByCode(code: code, userId: userId, email: email);
      if (!mounted) return;
      showAppNotice(context, 'Company beigetreten.',
          type: AppNoticeType.success);
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        friendlyErrorMessage(e, fallback: 'Beitritt fehlgeschlagen.'),
        type: AppNoticeType.error,
      );
    }
  }

  Future<void> _deleteCompany(String companyId, String name) async {
    final confirm = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Company loeschen?'),
            content: Text('Soll die Company "$name" wirklich geloescht werden?'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Abbrechen')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Loeschen')),
            ],
          ),
        ) ??
        false;
    if (!confirm) return;
    try {
      await _service.deleteCompany(companyId);
      if (!mounted) return;
      showAppNotice(context, 'Company geloescht.', type: AppNoticeType.success);
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        friendlyErrorMessage(e, fallback: 'Company konnte nicht geloescht werden.'),
        type: AppNoticeType.error,
      );
    }
  }

  Future<void> _leaveCompany(String companyId, String name, String userId) async {
    final confirm = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Company verlassen?'),
            content: Text('Soll "$name" aus deiner Liste entfernt werden?'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Abbrechen')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Verlassen')),
            ],
          ),
        ) ??
        false;
    if (!confirm) return;
    try {
      await _service.leaveCompany(companyId: companyId, userId: userId);
      if (!mounted) return;
      showAppNotice(context, 'Company verlassen.', type: AppNoticeType.success);
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        friendlyErrorMessage(e, fallback: 'Company konnte nicht verlassen werden.'),
        type: AppNoticeType.error,
      );
    }
  }

  Future<void> _showMembersDialog({
    required String companyId,
    required String companyName,
    required String currentUserId,
    required CompanyRole selfRole,
  }) async {
    final canManage = selfRole == CompanyRole.company_owner ||
        selfRole == CompanyRole.company_admin;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Mitglieder - $companyName'),
        content: SizedBox(
          width: 420,
          child: StreamBuilder<List<CompanyMember>>(
            stream: _service.streamMembers(companyId),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const SizedBox(
                  height: 120,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (snapshot.hasError) {
                return const SizedBox(
                  height: 120,
                  child: Center(child: Text('Mitglieder konnten nicht geladen werden.')),
                );
              }
              final members = snapshot.data ?? const <CompanyMember>[];
              if (members.isEmpty) {
                return const SizedBox(
                    height: 120, child: Center(child: Text('Keine Mitglieder.')));
              }

              return ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: members.length,
                  itemBuilder: (context, index) {
                    final m = members[index];
                    final isSelf = m.userId == currentUserId;
                    final canRemove = canManage &&
                        !isSelf &&
                        m.role != CompanyRole.company_owner;
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.person_outline),
                      title: Text(m.email),
                      subtitle: Text('Rolle: ${m.role.value}'),
                      trailing: canRemove
                          ? IconButton(
                              tooltip: 'Aus Company entfernen',
                              icon: const Icon(Icons.person_remove_alt_1_outlined),
                              onPressed: () async {
                                final ok = await showDialog<bool>(
                                      context: context,
                                      builder: (_) => AlertDialog(
                                        title: const Text('Mitglied entfernen?'),
                                        content: Text(
                                            '${m.email} aus der Company entfernen?'),
                                        actions: [
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(context, false),
                                            child: const Text('Abbrechen'),
                                          ),
                                          FilledButton(
                                            onPressed: () =>
                                                Navigator.pop(context, true),
                                            child: const Text('Entfernen'),
                                          ),
                                        ],
                                      ),
                                    ) ??
                                    false;
                                if (!ok) return;
                                try {
                                  await _service.removeMember(
                                    companyId: companyId,
                                    userId: m.userId,
                                  );
                                  if (!context.mounted) return;
                                  showAppNotice(
                                    context,
                                    'Mitglied entfernt.',
                                    type: AppNoticeType.success,
                                  );
                                } catch (e) {
                                  if (!context.mounted) return;
                                  showAppNotice(
                                    context,
                                    friendlyErrorMessage(
                                      e,
                                      fallback:
                                          'Mitglied konnte nicht entfernt werden.',
                                    ),
                                    type: AppNoticeType.error,
                                  );
                                }
                              },
                            )
                          : null,
                    );
                  },
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Schliessen'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthProvider>().user;
    if (user == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final userEmail = (user.email ?? '').toLowerCase();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Company Group'),
        actions: [
          IconButton(
            onPressed: () => _joinByCode(user.uid, userEmail),
            icon: const Icon(Icons.group_add_outlined),
            tooltip: 'Company beitreten',
          ),
          IconButton(
            onPressed: () => _createCompany(user.uid, userEmail),
            icon: const Icon(Icons.add_business_outlined),
            tooltip: 'Company erstellen',
          ),
        ],
      ),
      body: StreamBuilder<List<CompanyMember>>(
        stream: _service.streamUserMemberships(user.uid),
        builder: (context, membershipSnapshot) {
          if (membershipSnapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (membershipSnapshot.hasError) {
            return const Center(
                child: Text('Company-Rollen konnten nicht geladen werden.'));
          }
          final memberships = membershipSnapshot.data ?? const <CompanyMember>[];
          final roleByCompanyId = {
            for (final m in memberships) m.companyId: m.role,
          };

          return StreamBuilder(
            stream: _service.streamUserCompanies(user.uid),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return const Center(
                    child: Text('Companies konnten nicht geladen werden.'));
              }
              final companies = snapshot.data ?? const [];
              if (companies.isEmpty) {
                return const Center(child: Text('Keine Company vorhanden.'));
              }
              return ListView.builder(
                itemCount: companies.length,
                itemBuilder: (context, i) {
                  final c = companies[i];
                  final role =
                      roleByCompanyId[c.id] ?? CompanyRole.company_member;
                  final isOwner = role == CompanyRole.company_owner;
                  final canManageMembers = role == CompanyRole.company_owner ||
                      role == CompanyRole.company_admin;
                  return ListTile(
                    title: Text(c.name),
                    subtitle: Text('Code: ${c.joinCode}'),
                    trailing: PopupMenuButton<String>(
                      onSelected: (value) async {
                        if (value == 'copy_code') {
                          await Clipboard.setData(ClipboardData(text: c.joinCode));
                          if (!context.mounted) return;
                          showAppNotice(context, 'Code kopiert.',
                              type: AppNoticeType.success);
                          return;
                        }
                        if (value == 'members' && canManageMembers) {
                          await _showMembersDialog(
                            companyId: c.id,
                            companyName: c.name,
                            currentUserId: user.uid,
                            selfRole: role,
                          );
                          return;
                        }
                        if (value == 'delete' && isOwner) {
                          await _deleteCompany(c.id, c.name);
                          return;
                        }
                        if (value == 'migrate_catalog' && isOwner) {
                          try {
                            await _service.migrateCurrentUserCatalogToCompany(
                              userId: user.uid,
                              companyId: c.id,
                            );
                            if (!context.mounted) return;
                            showAppNotice(
                              context,
                              'Eigener Katalog in Company übernommen.',
                              type: AppNoticeType.success,
                            );
                          } catch (e) {
                            if (!context.mounted) return;
                            showAppNotice(
                              context,
                              friendlyErrorMessage(
                                e,
                                fallback: 'Katalog konnte nicht übernommen werden.',
                              ),
                              type: AppNoticeType.error,
                            );
                          }
                          return;
                        }
                        if (value == 'leave' && !isOwner) {
                          await _leaveCompany(c.id, c.name, user.uid);
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem<String>(
                          value: 'copy_code',
                          child: Text('Code kopieren'),
                        ),
                        if (canManageMembers)
                          const PopupMenuItem<String>(
                            value: 'members',
                            child: Text('Mitglieder verwalten'),
                          ),
                        if (isOwner)
                          const PopupMenuItem<String>(
                            value: 'migrate_catalog',
                            child: Text('Katalog übernehmen'),
                          ),
                        if (isOwner)
                          const PopupMenuItem<String>(
                            value: 'delete',
                            child: Text('Company loeschen'),
                          )
                        else
                          const PopupMenuItem<String>(
                            value: 'leave',
                            child: Text('Company verlassen'),
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}
