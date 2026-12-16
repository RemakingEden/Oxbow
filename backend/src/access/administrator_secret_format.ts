export function isAdministratorSecret(value: string): boolean {
  return Array.from(value).length >= 8;
}
