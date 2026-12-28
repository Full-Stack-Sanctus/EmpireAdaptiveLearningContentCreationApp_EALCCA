import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/google_auth_service.dart';
import '../services/event_tracking_service.dart';

class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key});
  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  final _auth = GoogleAuthService();
  final _formKey = GlobalKey<FormState>();
  final _displayName = TextEditingController();
  final _bio = TextEditingController();
  final _profession = TextEditingController();
  final _niche = TextEditingController();
  final _audience = TextEditingController();
  final _interests = TextEditingController();
  bool _busy = false;
  String? _email, _name, _avatar;
  bool _backendSession = false;
  static const _legacyProfileKey = 'empire_user_profile_v1';
  String _profileStorageKey = 'empire_user_profile_v1_local';
  String _profileKeyFor(String? userId) => userId == null || userId.isEmpty
    ? 'empire_user_profile_v1_local' : 'empire_user_profile_v1_$userId';
  static const _profileUrl = String.fromEnvironment('PROFILE_URL');

  @override
  void initState() { super.initState(); _restore(); }

  @override
  void dispose() {
    _displayName.dispose(); _bio.dispose(); _profession.dispose();
    _niche.dispose(); _audience.dispose(); _interests.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final profile = await _auth.restoredProfile();
    final avatar = await _auth.avatarUrl();
    _profileStorageKey = _profileKeyFor(profile?['user_id']);
    final prefs = await SharedPreferences.getInstance();
    var saved = prefs.getString(_profileStorageKey) ??
      (profile == null ? prefs.getString(_legacyProfileKey) : null);
    if (profile != null) {
      final remote = await _fetchProfile();
      if (remote != null) {
        await prefs.setString(_profileStorageKey, jsonEncode(remote));
        saved = jsonEncode(remote);
      }
    }
    if (!mounted) return;
    if (saved != null) {
      final data = jsonDecode(saved) as Map<String, dynamic>;
      _displayName.text = '${data['display_name'] ?? ''}';
      _bio.text = '${data['bio'] ?? ''}';
      _profession.text = '${data['profession'] ?? ''}';
      _niche.text = '${data['primary_niche'] ?? ''}';
      _audience.text = '${data['target_audience'] ?? ''}';
      _interests.text = '${(data['interests'] as List? ?? []).join(', ')}';
    }
    setState(() {
      _email = profile?['email']; _name = profile?['name'];
      _avatar = avatar ?? (saved == null ? null : (jsonDecode(saved) as Map<String, dynamic>)['avatar_url']?.toString()); _backendSession = profile != null;
      if (_displayName.text.isEmpty) _displayName.text = _name ?? '';
    });
    if (profile != null && saved != null) {
      await _syncProfile(Map<String, dynamic>.from(jsonDecode(saved) as Map));
    }
  }

  Future<Map<String, dynamic>?> _fetchProfile() async {
    if (_profileUrl.isEmpty) return null;
    final token = await _auth.accessToken();
    if (token == null || token.isEmpty) return null;
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(_profileUrl));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      final decoded = jsonDecode(body);
      if (decoded is! Map || decoded.isEmpty) return null;
      return Map<String, dynamic>.from(decoded);
    } catch (_) {
      return null;
    } finally { client.close(force: true); }
  }

  Future<bool> _syncProfile(Map<String, dynamic> data) async {
    if (_profileUrl.isEmpty) return false;
    final token = await _auth.accessToken();
    if (token == null || token.isEmpty) return false;
    final client = HttpClient();
    try {
      final request = await client.putUrl(Uri.parse(_profileUrl));
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.write(jsonEncode(data));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('Profile sync failed (${response.statusCode}): $body');
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('profile_sync_pending', false);
      return true;
    } catch (_) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('profile_sync_pending', true);
      return false;
    } finally { client.close(force: true); }
  }

  Future<void> _signIn() async {
    setState(() => _busy = true);
    try {
      final result = await _auth.signIn();
      final avatar = await _auth.avatarUrl();
      if (!mounted) return;
      setState(() {
        _email = '${result['email']}'; _name = '${result['name']}';
        _avatar = avatar; _backendSession = result['backend_session'] == true;
        _profileStorageKey = _profileKeyFor('${result['user_id'] ?? ''}');
        if (_displayName.text.isEmpty) _displayName.text = _name ?? '';
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Google account verified. Complete your creative profile below.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Google sign-in failed: $e')));
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _saveProfile() async {
    if (!_formKey.currentState!.validate()) return;
    final interests = _interests.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final data = {
      'display_name': _displayName.text.trim(), 'bio': _bio.text.trim(),
      'profession': _profession.text.trim(), 'primary_niche': _niche.text.trim(),
      'target_audience': _audience.text.trim(), 'interests': interests,
      'avatar_url': _avatar,
    };
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profileStorageKey, jsonEncode(data));
    final synced = await _syncProfile(data);
    for (final entry in data.entries) {
      await EventTrackingService().record('preference_updated',
        entityType: 'user_profile', entityId: entry.key,
        properties: {'preference_key': entry.key, 'value_present': '${entry.value}'.isNotEmpty});
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(synced
        ? 'Your creative profile has been saved and synced.'
        : 'Your profile is saved on this device and will sync when connected.')));
  }

  Future<void> _signOut() async {
    await _auth.signOut();
    if (!mounted) return;
    setState(() { _email = null; _name = null; _avatar = null; _backendSession = false; });
  }

  InputDecoration _decoration(String label, IconData icon) => InputDecoration(
    labelText: label, prefixIcon: Icon(icon), border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)));

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Your creative profile')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [Color(0xFF25165D), Color(0xFF8A52D6)]),
            borderRadius: BorderRadius.circular(26)),
          child: Row(children: [
            CircleAvatar(radius: 34, backgroundColor: Colors.white24,
              backgroundImage: _avatar != null ? NetworkImage(_avatar!) : null,
              child: _avatar == null ? const Icon(Icons.person_rounded, color: Colors.white, size: 34) : null),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_name?.isNotEmpty == true ? _name! : 'Build your creative identity',
                style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(_email ?? 'Sign in to sync your account securely',
                style: const TextStyle(color: Colors.white70), maxLines: 2),
            ])),
          ]),
        ),
        const SizedBox(height: 18),
        if (_email == null) FilledButton.icon(
          onPressed: _busy ? null : _signIn,
          icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.login_rounded),
          label: Text(_busy ? 'Connecting...' : 'Continue with Google'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        ) else ...[
          Row(children: [
            Icon(Icons.verified_user_rounded, color: _backendSession ? Colors.green : colors.error),
            const SizedBox(width: 8),
            Expanded(child: Text(_backendSession ? 'Authenticated account' : 'Backend session unavailable')),
            TextButton(onPressed: _signOut, child: const Text('Sign out')),
          ]),
          const SizedBox(height: 8),
          Form(key: _formKey, child: Column(children: [
            TextFormField(controller: _displayName, decoration: _decoration('Display name', Icons.badge_outlined),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter a display name' : null),
            const SizedBox(height: 12),
            TextFormField(controller: _bio, maxLines: 3, decoration: _decoration('Short bio', Icons.notes_rounded)),
            const SizedBox(height: 12),
            TextFormField(controller: _profession, decoration: _decoration('Profession / role', Icons.work_outline_rounded)),
            const SizedBox(height: 12),
            TextFormField(controller: _niche, decoration: _decoration('Primary content niche', Icons.category_outlined)),
            const SizedBox(height: 12),
            TextFormField(controller: _audience, decoration: _decoration('Who do you create for?', Icons.groups_outlined)),
            const SizedBox(height: 12),
            TextFormField(controller: _interests, decoration: _decoration('Interests (comma separated)', Icons.interests_outlined)),
            const SizedBox(height: 18),
            FilledButton.icon(onPressed: _saveProfile,
              icon: const Icon(Icons.save_rounded), label: const Text('Save creative profile'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52))),
          ])),
        ],
        const SizedBox(height: 16),
        Text('Your profile helps the app understand your niche, expertise, audience and content direction. Avoid entering secrets or sensitive personal information.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
        const SizedBox(height: 8),
        Text('Google sign-in requires your configured OAuth client and secure backend. Never place a Supabase service-role key or database password in the mobile app.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
      ]),
    );
  }
}
