import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';

/// Landscape-safe scrollable Dark Glassmorphism configuration screen for
/// LAN host, port, pairing token, and M3 Night Dim brightness mode.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
  });

  final DeskConsoleController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  late final TextEditingController _tokenController;

  bool _obscureToken = true;
  bool _nightDimEnabled = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.controller.config;
    _hostController = TextEditingController(text: existing?.host ?? '');
    _portController = TextEditingController(
      text: (existing?.port ?? ConnectionConfig.defaultPort).toString(),
    );
    _tokenController = TextEditingController(text: existing?.token ?? '');
    _nightDimEnabled = widget.controller.nightDimEnabled;
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _handleNightDimToggle(bool enabled) async {
    setState(() {
      _nightDimEnabled = enabled;
    });
    try {
      await widget.controller.setNightDimEnabled(enabled);
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: Color.alphaBlend(
            ColorUtils.withAlphaFactor(DarkGlassPalette.failureGlow, 0.24),
            ColorUtils.withAlphaFactor(DarkGlassPalette.surfaceElevated, 0.95),
          ),
          content: Text('儲存亮度模式失敗：$error'),
        ),
      );
    }
  }

  Future<void> _handleSave() async {
    if (_isSaving) {
      return;
    }
    final form = _formKey.currentState;
    if (form == null || !form.validate()) {
      return;
    }

    final port = int.parse(_portController.text.trim());
    final newConfig = ConnectionConfig(
      host: _hostController.text.trim(),
      port: port,
      token: _tokenController.text.trim(),
    );

    setState(() {
      _isSaving = true;
    });

    try {
      await widget.controller.setNightDimEnabled(_nightDimEnabled);
      await widget.controller.updateConfig(newConfig);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _isSaving = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: Color.alphaBlend(
            ColorUtils.withAlphaFactor(DarkGlassPalette.failureGlow, 0.24),
            ColorUtils.withAlphaFactor(DarkGlassPalette.surfaceElevated, 0.95),
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: ColorUtils.withAlphaFactor(
                DarkGlassPalette.failureGlow,
                0.7,
              ),
            ),
          ),
          content: Text('儲存設定失敗：$error'),
        ),
      );
    }
  }

  InputDecoration _glassInputDecoration({
    required Color accentColor,
    required String labelText,
    required String hintText,
    Widget? prefixIcon,
    Widget? suffixIcon,
  }) {
    final enabledBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(
        color: ColorUtils.withAlphaFactor(Colors.white, 0.14),
      ),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(
        color: ColorUtils.withAlphaFactor(accentColor, 0.85),
        width: 1.5,
      ),
    );

    return InputDecoration(
      labelText: labelText,
      hintText: hintText,
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: ColorUtils.withAlphaFactor(DarkGlassPalette.bgTopLeft, 0.56),
      border: enabledBorder,
      enabledBorder: enabledBorder,
      focusedBorder: focusedBorder,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accentColor = ColorUtils.parseHexColor(
      widget.controller.theme.accent,
      fallback: DarkGlassPalette.defaultAccent,
    );

    return Scaffold(
      backgroundColor: DarkGlassPalette.bgTopLeft,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('連線設定'),
        backgroundColor: ColorUtils.withAlphaFactor(
          DarkGlassPalette.surfaceBase,
          0.72,
        ),
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: DarkGlassBackground(
        accentColor: accentColor,
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 580),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 16,
                  ),
                  decoration: DarkGlassPalette.cardDecoration(
                    accentColor: accentColor,
                    borderRadius: 20,
                    tintStrength: 0.09,
                  ),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Expanded(
                              flex: 3,
                              child: TextFormField(
                                key: const Key('settings_host_field'),
                                controller: _hostController,
                                enabled: !_isSaving,
                                textInputAction: TextInputAction.next,
                                keyboardType: TextInputType.url,
                                autocorrect: false,
                                enableSuggestions: false,
                                decoration: _glassInputDecoration(
                                  accentColor: accentColor,
                                  labelText: '電腦區網 IP / 主機名稱',
                                  hintText: '例如 192.168.1.100',
                                  prefixIcon: const Icon(Icons.computer),
                                ),
                                validator: ConnectionConfig.validateHost,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              flex: 1,
                              child: TextFormField(
                                key: const Key('settings_port_field'),
                                controller: _portController,
                                enabled: !_isSaving,
                                textInputAction: TextInputAction.next,
                                keyboardType: TextInputType.number,
                                inputFormatters: <TextInputFormatter>[
                                  FilteringTextInputFormatter.digitsOnly,
                                  LengthLimitingTextInputFormatter(5),
                                ],
                                decoration: _glassInputDecoration(
                                  accentColor: accentColor,
                                  labelText: 'Port',
                                  hintText: '8765',
                                ),
                                validator: ConnectionConfig.validatePortText,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          key: const Key('settings_token_field'),
                          controller: _tokenController,
                          enabled: !_isSaving,
                          obscureText: _obscureToken,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.done,
                          onFieldSubmitted: (_) => _handleSave(),
                          decoration: _glassInputDecoration(
                            accentColor: accentColor,
                            labelText: '配對 Token',
                            hintText: '請輸入 pc-agent 終端機顯示的 Token',
                            prefixIcon: const Icon(Icons.key),
                            suffixIcon: IconButton(
                              key: const Key(
                                'settings_token_visibility_toggle',
                              ),
                              tooltip:
                                  _obscureToken ? '顯示 Token' : '隱藏 Token',
                              icon: Icon(
                                _obscureToken
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                              onPressed: () {
                                setState(() {
                                  _obscureToken = !_obscureToken;
                                });
                              },
                            ),
                          ),
                          validator: ConnectionConfig.validateToken,
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            color: ColorUtils.withAlphaFactor(
                              DarkGlassPalette.bgTopLeft,
                              0.48,
                            ),
                            border: Border.all(
                              color: ColorUtils.withAlphaFactor(
                                _nightDimEnabled ? accentColor : Colors.white,
                                _nightDimEnabled ? 0.45 : 0.12,
                              ),
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                _nightDimEnabled
                                    ? Icons.dark_mode_rounded
                                    : Icons.light_mode_rounded,
                                size: 20,
                                color: _nightDimEnabled
                                    ? accentColor
                                    : ColorUtils.withAlphaFactor(
                                        Colors.white,
                                        0.78,
                                      ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    const Text(
                                      '亮度模式',
                                      style: TextStyle(
                                        color: Color(0xFFF8FAFC),
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      _nightDimEnabled
                                          ? '夜間調暗（護眼省電）'
                                          : '常亮全亮',
                                      key: const Key(
                                        'settings_brightness_mode_label',
                                      ),
                                      style: TextStyle(
                                        color: ColorUtils.withAlphaFactor(
                                          Colors.white,
                                          0.66,
                                        ),
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Switch(
                                key: const Key('settings_night_dim_switch'),
                                value: _nightDimEnabled,
                                onChanged:
                                    _isSaving ? null : _handleNightDimToggle,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                '安全提醒：僅供區網內使用，請勿將 Port 轉發至網際網路。',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: ColorUtils.withAlphaFactor(
                                    Colors.white,
                                    0.68,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            FilledButton.icon(
                              key: const Key('settings_save_button'),
                              onPressed: _isSaving ? null : _handleSave,
                              icon: _isSaving
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.save),
                              label: Text(_isSaving ? '儲存中...' : '儲存並連線'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
