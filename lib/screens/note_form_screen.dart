import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

import '../models/project.dart';
import '../models/project_note.dart';
import '../providers/auth_provider.dart';
import '../services/project_note_service.dart';
import '../utils/app_notice.dart';
import '../utils/error_mapper.dart';
import '../utils/validators.dart';

class NoteFormScreen extends StatefulWidget {
  const NoteFormScreen({
    super.key,
    required this.project,
    this.note,
  });

  final Project project;
  final ProjectNote? note;

  @override
  State<NoteFormScreen> createState() => _NoteFormScreenState();
}

class _NoteFormScreenState extends State<NoteFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _textCtrl = TextEditingController();
  final _service = ProjectNoteService();
  final _speech = stt.SpeechToText();
  bool _busy = false;
  bool _speechReady = false;
  bool _listening = false;
  String _speechBaseText = '';

  bool get _isEdit => widget.note != null;

  @override
  void initState() {
    super.initState();
    _textCtrl.text = widget.note?.text ?? '';
    unawaited(_initSpeech());
  }

  @override
  void dispose() {
    _speech.stop();
    _textCtrl.dispose();
    super.dispose();
  }

  Future<void> _initSpeech() async {
    try {
      final available = await _speech.initialize();
      if (!mounted) return;
      setState(() => _speechReady = available);
    } catch (_) {
      if (!mounted) return;
      setState(() => _speechReady = false);
    }
  }

  Future<void> _toggleSpeechInput() async {
    if (_listening) {
      await _speech.stop();
      if (!mounted) return;
      setState(() => _listening = false);
      return;
    }

    if (!_speechReady) {
      await _initSpeech();
      if (!_speechReady) {
        if (!mounted) return;
        showAppNotice(
          context,
          'Spracheingabe ist auf diesem Gerät nicht verfügbar.',
          type: AppNoticeType.info,
        );
        return;
      }
    }

    _speechBaseText = _textCtrl.text.trim();
    await _speech.listen(
      localeId: 'de_DE',
      onResult: (result) {
        final words = result.recognizedWords.trim();
        if (words.isEmpty) return;
        final merged = _speechBaseText.isEmpty
            ? words
            : '$_speechBaseText $words'.trim();
        _textCtrl.value = TextEditingValue(
          text: merged,
          selection: TextSelection.collapsed(offset: merged.length),
        );
      },
      listenOptions: stt.SpeechListenOptions(
        partialResults: true,
        cancelOnError: true,
      ),
    );
    if (!mounted) return;
    setState(() => _listening = true);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final user = context.read<AuthProvider>().user;
    if (user == null) return;

    setState(() => _busy = true);
    try {
      var queuedOffline = false;
      final future = _isEdit
          ? _service.updateNote(
              noteId: widget.note!.id,
              text: _textCtrl.text.trim(),
            )
          : _service.addNote(
              projectId: widget.project.id,
              text: _textCtrl.text.trim(),
              createdBy: user.uid,
              type: 'note',
            );
      await future.timeout(
        const Duration(milliseconds: 1200),
        onTimeout: () {
          queuedOffline = true;
        },
      );
      if (!mounted) return;
      Navigator.pop(context);
      showAppNotice(
        context,
        queuedOffline
            ? 'Offline gespeichert. Sync folgt automatisch.'
            : (_isEdit ? 'Notiz aktualisiert.' : 'Notiz gespeichert.'),
        type: AppNoticeType.success,
      );
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        friendlyErrorMessage(e,
            fallback: _isEdit
                ? 'Notiz konnte nicht aktualisiert werden.'
                : 'Notiz konnte nicht gespeichert werden.'),
        type: AppNoticeType.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isEdit ? 'Notiz bearbeiten' : 'Notiz hinzufuegen'),
      ),
      body: IgnorePointer(
        ignoring: _busy,
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            Form(
              key: _formKey,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .surfaceContainerHighest
                      .withValues(
                        alpha: Theme.of(context).brightness == Brightness.dark
                            ? 0.22
                            : 0.45,
                      ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  children: [
                    TextFormField(
                      controller: _textCtrl,
                      minLines: 3,
                      maxLines: 8,
                      decoration: InputDecoration(
                        labelText: 'Notiz',
                        suffixIcon: IconButton(
                          onPressed: _toggleSpeechInput,
                          tooltip: _listening
                              ? 'Spracheingabe stoppen'
                              : 'Spracheingabe starten',
                          icon: Icon(_listening ? Icons.mic : Icons.mic_none),
                        ),
                      ),
                      validator: (v) =>
                          Validators.requiredText(v, label: 'Notiz'),
                    ),
                    const SizedBox(height: 16),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        onPressed: _save,
                        icon: const Icon(Icons.save_outlined),
                        label: const Text('Speichern'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
