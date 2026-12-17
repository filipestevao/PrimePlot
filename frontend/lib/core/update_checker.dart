// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

const String _releasesPage =
    'https://github.com/filipestevao/PrimePlot/releases';
// All current PrimePlot releases are marked prerelease, and GitHub's
// `/releases/latest` endpoint ignores those (404). Read the list instead and
// pick the highest non-draft tag.
const String _releasesApi =
    'https://api.github.com/repos/filipestevao/PrimePlot/releases?per_page=20';

/// Guards against duplicate startup checks when the shell remounts (theme
/// changes). Manual checks intentionally bypass this guard.
bool _startupCheckStarted = false;

/// Outcome of a single update lookup against GitHub.
enum UpdateCheckOutcome { updateAvailable, upToDate, failed }

/// Result of checking the releases list for a newer version.
class UpdateCheckResult {
  final UpdateCheckOutcome outcome;
  final String? latestVersion;

  const UpdateCheckResult._(this.outcome, [this.latestVersion]);

  const UpdateCheckResult.updateAvailable(String version)
    : this._(UpdateCheckOutcome.updateAvailable, version);

  const UpdateCheckResult.upToDate() : this._(UpdateCheckOutcome.upToDate);

  const UpdateCheckResult.failed() : this._(UpdateCheckOutcome.failed);
}

/// Checks GitHub for a newer release at startup and shows a dialog when one
/// is found.
///
/// Runs at most once per process. Network failures and rate limits are
/// silently ignored so startup is never blocked.
Future<void> checkForUpdates(
  BuildContext context,
  String currentVersion,
) async {
  if (_startupCheckStarted) return;
  _startupCheckStarted = true;

  final result = await fetchUpdateAvailability(currentVersion);
  if (result.outcome == UpdateCheckOutcome.updateAvailable &&
      result.latestVersion != null &&
      context.mounted) {
    await _showUpdateAvailableDialog(
      context,
      currentVersion,
      result.latestVersion!,
    );
  }
}

/// Runs an on-demand update check and shows the same update-available dialog
/// as the startup check. Callers receive the outcome so they can surface
/// up-to-date or failure feedback.
Future<UpdateCheckResult> checkForUpdatesNow(
  BuildContext context,
  String currentVersion,
) async {
  final result = await fetchUpdateAvailability(currentVersion);
  if (result.outcome == UpdateCheckOutcome.updateAvailable &&
      result.latestVersion != null &&
      context.mounted) {
    await _showUpdateAvailableDialog(
      context,
      currentVersion,
      result.latestVersion!,
    );
  }
  return result;
}

/// Queries the GitHub releases API and compares the highest non-draft tag
/// against [currentVersion]. Network errors, rate limits and malformed
/// responses map to [UpdateCheckOutcome.failed].
Future<UpdateCheckResult> fetchUpdateAvailability(
  String currentVersion, {
  http.Client? client,
}) async {
  try {
    final headers = const {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'PrimePlot',
    };
    final uri = Uri.parse(_releasesApi);
    final response =
        await (client == null
                ? http.get(uri, headers: headers)
                : client.get(uri, headers: headers))
            .timeout(const Duration(seconds: 5));
    if (response.statusCode != 200) return const UpdateCheckResult.failed();

    final data = jsonDecode(response.body);
    if (data is! List) return const UpdateCheckResult.failed();
    String? latestTag;
    for (final release in data) {
      if (release is! Map<String, dynamic>) continue;
      if (release['draft'] == true) continue;
      final tag = release['tag_name'];
      if (tag is! String || tag.trim().isEmpty) continue;
      if (latestTag == null || _isNewer(tag, latestTag)) {
        latestTag = tag;
      }
    }
    if (latestTag == null) return const UpdateCheckResult.failed();
    final latest = _normalizeVersion(latestTag);
    if (latest.isEmpty || !_isNewer(latest, currentVersion)) {
      return const UpdateCheckResult.upToDate();
    }
    return UpdateCheckResult.updateAvailable(latest);
  } catch (_) {
    return const UpdateCheckResult.failed();
  }
}

Future<void> _showUpdateAvailableDialog(
  BuildContext context,
  String currentVersion,
  String latestVersion,
) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Update Available'),
      content: Text(
        'PrimePlot $latestVersion is available (you have $currentVersion).\n\n'
        'Visit the releases page to download the latest version.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Later'),
        ),
        TextButton(
          onPressed: () {
            Navigator.pop(ctx);
            launchUrl(
              Uri.parse(_releasesPage),
              mode: LaunchMode.externalApplication,
            ).ignore();
          },
          child: const Text('View Releases'),
        ),
      ],
    ),
  );
}

String _normalizeVersion(String tag) {
  final stripped = tag.trim().replaceFirst(RegExp(r'^[vV]'), '');
  return stripped.split(RegExp(r'[+-]')).first.trim();
}

bool _isNewer(String latest, String current) {
  final l = _parseVersion(latest);
  final c = _parseVersion(current);
  final length = l.length > c.length ? l.length : c.length;
  for (var i = 0; i < length; i++) {
    final lv = i < l.length ? l[i] : 0;
    final cv = i < c.length ? c[i] : 0;
    if (lv > cv) return true;
    if (lv < cv) return false;
  }
  return false;
}

List<int> _parseVersion(String version) {
  return _normalizeVersion(
    version,
  ).split('.').map((part) => int.tryParse(part) ?? 0).toList();
}
