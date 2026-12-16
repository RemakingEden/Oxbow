bool isAdministratorSecret(String value) =>
    RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(value) ||
    RegExp(r'^[A-Za-z0-9+/]{43}=$').hasMatch(value) ||
    RegExp(r'^(?:[a-z]{3,} ){3,}[a-z]{3,}$').hasMatch(value);
