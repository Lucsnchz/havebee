// Lo que el guardián necesita de macOS y no se puede escribir en Swift: abrir un programa en una terminal
// (entre fork y exec no puede correr Swift) y pasar una terminal ya abierta por un socket.
#ifndef CGUARDIAN_H
#define CGUARDIAN_H

#include <mach/message.h>
#include <sys/ioctl.h>
#include <sys/types.h>

/// Abre `path` en una terminal nueva. Devuelve su pid y deja en `master` el lado de quien la mira, que los
/// programas que se abran después no heredan. -1 si no se pudo, con la causa en errno. Si el programa no existe,
/// termina con el código 127, como en un shell.
pid_t guardian_spawn_in_terminal(const char *path, char *const argv[], char *const envp[], const char *directory,
                                 const struct winsize *size, int *master);

/// Abre el guardián suelto: en su propia sesión, responsable de sí mismo ante los permisos de macOS, sin nada
/// de quien lo abre salvo `listener`, que recibe como descriptor 3 (-1: nada). Devuelve 0, o la causa.
int guardian_spawn_detached(const char *path, char *const argv[], char *const envp[], int listener, pid_t *pid);

/// Manda `data` con el descriptor `fd` pegado. Devuelve cuántos bytes salieron, o -1.
ssize_t guardian_send_with_descriptor(int socket, const void *data, size_t length, int fd);

/// Recibe hasta `length` bytes y, si vino, un descriptor (si no, -1), que los programas que se abran después no heredan.
ssize_t guardian_receive_with_descriptor(int socket, void *data, size_t length, int *fd);

/// Quién está del otro lado de un socket local. Devuelve 0, o -1.
int guardian_peer_token(int socket, audit_token_t *token);

#endif
