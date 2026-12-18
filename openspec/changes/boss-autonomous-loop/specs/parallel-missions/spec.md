# Spec Delta

## REMOVED Requirements

### Requirement: Hard concurrency limit
**Reason**: Parallel missions are removed; the autonomous boss processes exactly one active change at a time.
**Migration**: Queue changes serially and let the loop start the next one after archive.

### Requirement: Worktree-only parallel mode
**Reason**: Parallel missions are removed; the autonomous boss processes exactly one active change at a time.
**Migration**: Queue changes serially and let the loop start the next one after archive.

### Requirement: Touches declaration
**Reason**: Parallel missions are removed; the autonomous boss processes exactly one active change at a time.
**Migration**: Queue changes serially and let the loop start the next one after archive.

### Requirement: Lock conflict
**Reason**: Parallel missions are removed; the autonomous boss processes exactly one active change at a time.
**Migration**: Queue changes serially and let the loop start the next one after archive.

### Requirement: Mission slot filling
**Reason**: Parallel missions are removed; the autonomous boss processes exactly one active change at a time.
**Migration**: Queue changes serially and let the loop start the next one after archive.

### Requirement: Resource soft stop
**Reason**: Parallel missions are removed; the autonomous boss processes exactly one active change at a time.
**Migration**: Queue changes serially and let the loop start the next one after archive.

### Requirement: Merge overlap backstop
**Reason**: Parallel missions are removed; the autonomous boss processes exactly one active change at a time.
**Migration**: Queue changes serially and let the loop start the next one after archive.

### Requirement: Plan lock assignment
**Reason**: Parallel missions are removed; the autonomous boss processes exactly one active change at a time.
**Migration**: Queue changes serially and let the loop start the next one after archive.
