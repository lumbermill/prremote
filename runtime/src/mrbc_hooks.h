/* Hooks into mruby/c, force-included (-include) into every source of the
 * runtime so that the vendored mruby/c tree stays unmodified. */

#ifndef PRR_MRBC_HOOKS_H_
#define PRR_MRBC_HOOKS_H_

struct VM;

/* A task ended with an uncaught exception: runtime.c prints it, except
 * SystemExit (raised by exit), and releases it. */
void prr_uncaught_exception(struct VM *vm);
#define MRBC_ABORT_BY_EXCEPTION(vm) prr_uncaught_exception(vm)

#endif /* PRR_MRBC_HOOKS_H_ */
