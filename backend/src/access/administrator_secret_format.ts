export function isAdministratorSecret(value: string): boolean {
  return (
    /^[a-f0-9]{64}$/i.test(value) ||
    /^[A-Za-z0-9+/]{43}=$/.test(value) ||
    /^(?:[a-z]{3,} ){3,}[a-z]{3,}$/.test(value)
  );
}
