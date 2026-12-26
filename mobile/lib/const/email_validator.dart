class EmailValidationHelper {
  static final RegExp _localRegExp = RegExp(
    r"^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+$",
  );
  static final RegExp _labelRegExp = RegExp(
    r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$',
  );
  static final RegExp _tldRegExp = RegExp(r'^[a-zA-Z]{2,24}$');

  static const Map<String, String> _commonDomainTypos = {
    'gmil.com': 'gmail.com',
    'gmial.com': 'gmail.com',
    'gmai.com': 'gmail.com',
    'gmal.com': 'gmail.com',
    'gmsil.com': 'gmail.com',
    'gnail.com': 'gmail.com',
    'gmaill.com': 'gmail.com',
    'gamil.com': 'gmail.com',
    'gimail.com': 'gmail.com',
    'gmaul.com': 'gmail.com',
    'gemail.com': 'gmail.com',
    'gmaio.com': 'gmail.com',
    'gmail.con': 'gmail.com',
    'gmail.cmo': 'gmail.com',
    'gmail.cm': 'gmail.com',
    'gmail.co': 'gmail.com',
    'gmail.om': 'gmail.com',
    'gmail.ocm': 'gmail.com',
    'gmail.comm': 'gmail.com',
    'gmail.cpm': 'gmail.com',
    'yaho.com': 'yahoo.com',
    'yahooo.com': 'yahoo.com',
    'yhaoo.com': 'yahoo.com',
    'yhoo.com': 'yahoo.com',
    'yaoo.com': 'yahoo.com',
    'yahoo.con': 'yahoo.com',
    'yahoo.cmo': 'yahoo.com',
    'yahoo.cm': 'yahoo.com',
    'ymail.con': 'ymail.com',
    'outlok.com': 'outlook.com',
    'outllok.com': 'outlook.com',
    'outloo.com': 'outlook.com',
    'outook.com': 'outlook.com',
    'outlook.con': 'outlook.com',
    'outlook.cm': 'outlook.com',
    'hotmal.com': 'hotmail.com',
    'hotmai.com': 'hotmail.com',
    'hotmial.com': 'hotmail.com',
    'hotmil.com': 'hotmail.com',
    'hotmaill.com': 'hotmail.com',
    'hotmail.con': 'hotmail.com',
    'hotmail.cm': 'hotmail.com',
    'icloud.con': 'icloud.com',
    'icoud.com': 'icloud.com',
    'iclod.com': 'icloud.com',
    'icloud.cm': 'icloud.com',
    'proton.con': 'proton.me',
    'protonmail.con': 'protonmail.com',
    'protonmai.com': 'protonmail.com',
    'live.con': 'live.com',
    'aol.con': 'aol.com',
  };

  static const Map<String, String> _tldTypos = {
    'con': 'com',
    'cmo': 'com',
    'ocm': 'com',
    'comm': 'com',
    'cpm': 'com',
    'vom': 'com',
    'xom': 'com',
    'ogr': 'org',
  };

  static const Set<String> _knownProviders = {
    'gmail.com',
    'yahoo.com',
    'outlook.com',
    'hotmail.com',
    'icloud.com',
    'proton.me',
    'protonmail.com',
    'live.com',
    'ymail.com',
    'aol.com',
    'zoho.com',
    'msn.com',
  };

  static const Set<String> _safeNonTypoDomains = {
    'gmail.com',
    'yahoo.com',
    'outlook.com',
    'hotmail.com',
    'icloud.com',
    'proton.me',
    'protonmail.com',
    'live.com',
    'ymail.com',
    'aol.com',
    'zoho.com',
    'msn.com',
    'mail.com',
    'pm.me',
    'gmx.com',
    'me.com',
    'mac.com',
    'qq.com',
    '163.com',
    '126.com',
    'yahoo.co.in',
    'yahoo.co.uk',
    'yahoo.in',
    'rediffmail.com',
    'fastmail.com',
    'hey.com',
  };

  static const List<String> _fuzzyProviderTargets = [
    'gmail.com',
    'yahoo.com',
    'outlook.com',
    'hotmail.com',
    'icloud.com',
    'protonmail.com',
  ];

  static const Set<String> _disposableOrReservedDomains = {
    'example.com',
    'example.org',
    'example.net',
    'test.com',
    'localhost',
    'invalid',
    'mailinator.com',
    'guerrillamail.com',
    'guerrillamail.info',
    'sharklasers.com',
    'tempmail.com',
    'temp-mail.org',
    '10minutemail.com',
    '10minutemail.net',
    'yopmail.com',
    'yopmail.fr',
    'trashmail.com',
    'throwawaymail.com',
    'dispostable.com',
    'maildrop.cc',
    'getnada.com',
    'fakeinbox.com',
  };

  static String normalize(String raw) => raw.trim().toLowerCase();

  static String? validateFormat(
    String? raw, {
    String emptyMessage = 'Email is required',
    String invalidMessage = 'Enter a valid email',
  }) {
    final normalized = normalize(raw ?? '');
    if (normalized.isEmpty) {
      return emptyMessage;
    }
    if (normalized.length > 254 || RegExp(r'\s').hasMatch(normalized)) {
      return invalidMessage;
    }

    final parts = normalized.split('@');
    if (parts.length != 2) {
      return invalidMessage;
    }
    final local = parts[0];
    final domain = parts[1];

    if (local.isEmpty ||
        local.length > 64 ||
        local.startsWith('.') ||
        local.endsWith('.') ||
        local.contains('..') ||
        !_localRegExp.hasMatch(local)) {
      return invalidMessage;
    }

    final labels = domain.split('.');
    if (domain.length > 253 ||
        labels.length < 2 ||
        labels.any((l) => !_labelRegExp.hasMatch(l)) ||
        !_tldRegExp.hasMatch(labels.last)) {
      return invalidMessage;
    }

    return null;
  }

  static String? suggestCorrection(String? raw) {
    final normalized = normalize(raw ?? '');
    if (validateFormat(normalized) != null) return null;

    final parts = normalized.split('@');
    final local = parts[0];
    final domain = parts[1];

    final direct = _commonDomainTypos[domain];
    if (direct != null) {
      return '$local@$direct';
    }

    final dotIdx = domain.lastIndexOf('.');
    if (dotIdx > 0 && dotIdx < domain.length - 1) {
      final base = domain.substring(0, dotIdx);
      final tld = domain.substring(dotIdx + 1);
      final fixedTld = _tldTypos[tld];
      if (fixedTld != null) {
        final candidate = '$base.$fixedTld';
        if (_knownProviders.contains(candidate)) {
          return '$local@$candidate';
        }
      }
    }

    if (!_safeNonTypoDomains.contains(domain)) {
      for (final target in _fuzzyProviderTargets) {
        if (_isEditDistanceOne(domain, target)) {
          return '$local@$target';
        }
      }
    }
    return null;
  }

  static bool _isEditDistanceOne(String a, String b) {
    if ((a.length - b.length).abs() > 1) return false;
    if (a == b) return false;

    // Adjacent transposition check (same length)
    if (a.length == b.length) {
      var diffs = 0;
      for (var i = 0; i < a.length; i++) {
        if (a.codeUnitAt(i) != b.codeUnitAt(i)) {
          if (diffs == 0 &&
              i + 1 < a.length &&
              a.codeUnitAt(i) == b.codeUnitAt(i + 1) &&
              a.codeUnitAt(i + 1) == b.codeUnitAt(i)) {
            i++;
            diffs++;
            continue;
          }
          diffs++;
          if (diffs > 1) return false;
        }
      }
      return diffs == 1;
    }

    final shorter = a.length < b.length ? a : b;
    final longer = a.length < b.length ? b : a;
    var i = 0;
    var j = 0;
    var skipped = false;
    while (i < shorter.length && j < longer.length) {
      if (shorter.codeUnitAt(i) == longer.codeUnitAt(j)) {
        i++;
        j++;
      } else {
        if (skipped) return false;
        skipped = true;
        j++;
      }
    }
    return true;
  }

  static String? validateRegistrationEmail(String? raw) {
    final formatErr = validateFormat(
      raw,
      emptyMessage: 'Email is required',
      invalidMessage: 'Enter a valid email',
    );
    if (formatErr != null) return formatErr;

    final normalized = normalize(raw!);
    final domain = normalized.split('@').last;
    if (_disposableOrReservedDomains.contains(domain) ||
        domain.endsWith('.invalid') ||
        domain.endsWith('.local') ||
        domain.endsWith('.localhost') ||
        domain.endsWith('.test')) {
      return 'Disposable or reserved email domains are not allowed';
    }

    final suggestion = suggestCorrection(normalized);
    if (suggestion != null) {
      return 'Did you mean $suggestion?';
    }
    return null;
  }
}
