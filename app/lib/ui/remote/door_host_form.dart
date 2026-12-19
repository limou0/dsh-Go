import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../remote/door/door_host_config.dart';
import '../../state/door_hosts_state.dart';
import '../providers/provider_widgets.dart' show FormFieldBlock, FormFieldGroup;
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';

/// Add or edit a 门口 host: a name and the address of the DSH front end
/// (usually its Tailscale address and port).
class DoorHostFormPage extends ConsumerStatefulWidget {
  const DoorHostFormPage({super.key, this.existing});

  /// Null to add a new host.
  final DoorHostConfig? existing;

  @override
  ConsumerState<DoorHostFormPage> createState() => _DoorHostFormPageState();
}

class _DoorHostFormPageState extends ConsumerState<DoorHostFormPage> {
  late final TextEditingController _name = TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _address = TextEditingController(text: widget.existing?.baseUrl ?? '');
  bool _saving = false;
  String? _addressError;
  String? _formError;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final normalized = DoorHostConfig.normalizeDoorBaseUrl(_address.text);
    if (normalized == null) {
      setState(() {
        _addressError = context.l10n.doorAddressInvalid;
        _formError = null;
      });
      return;
    }
    final name = _name.text.trim();
    final config = DoorHostConfig(
      id: widget.existing?.id ?? DoorHostConfig.newId(),
      name: name.isEmpty ? Uri.parse(normalized).host : name,
      baseUrl: normalized,
    );
    setState(() {
      _saving = true;
      _addressError = null;
      _formError = null;
    });
    try {
      final saved = await ref.read(doorHostsProvider.notifier).saveDoor(config);
      if (!mounted) return;
      if (!saved) {
        setState(() => _formError = context.l10n.commonSaveFailed);
        return;
      }
      Navigator.of(context).pop(config);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final editing = widget.existing != null;
    final scheme = Theme.of(context).colorScheme;
    final mono = AppType.mono(size: 15, color: scheme.onSurface, height: 1.4);
    return AppPage.list(
      title: editing ? l10n.doorEdit : l10n.doorAdd,
      subtitle: Text(l10n.doorIntro),
      children: [
        SettingsSection(
          title: l10n.remoteHostBasicInfo,
          children: [
            FormFieldGroup(
              children: [
                FormFieldBlock(
                  label: l10n.commonName,
                  child: TextField(
                    controller: _name,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(hintText: l10n.remoteHostNameHint),
                  ),
                ),
                FormFieldBlock(
                  error: _addressError,
                  label: l10n.doorAddressLabel,
                  child: TextField(
                    controller: _address,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    textInputAction: TextInputAction.done,
                    style: mono,
                    onChanged: (_) {
                      if (_addressError != null) setState(() => _addressError = null);
                    },
                    onSubmitted: (_) {
                      if (!_saving) _save();
                    },
                    decoration: InputDecoration(
                      hintText: l10n.doorAddressHint,
                      error: _addressError == null ? null : const SizedBox.shrink(),
                    ),
                  ),
                ),
              ],
            ),
            if (_formError case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Text(error, style: TextStyle(color: DshColors.of(context).danger)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(l10n.commonSave),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
