# Spec Delta

## MODIFIED Requirements

### Requirement: ACP session lifecycle

The runtime SHALL initialize the ACP connection, create the session with the
apply root as its working directory, send the configured apply prompt, record
the session id, and close the session and terminate its complete process tree
when the apply finishes or is discarded. It SHALL abort and delete the stored
agent session once the apply no longer owns it.

#### Scenario: Session uses the apply root

- **WHEN** the apply runs in a worktree
- **THEN** the ACP session's working directory is that worktree

#### Scenario: Prompt is the configured apply prompt

- **WHEN** the session is ready
- **THEN** the runtime sends the runner's apply prompt with the change name

#### Scenario: Finish closes the session

- **WHEN** the apply is finished or abandoned
- **THEN** the runtime closes the ACP session, terminates the agent's complete
  owned process tree, verifies it is gone and reports any survivor

#### Scenario: Stored session is cleaned up

- **WHEN** an OpenCode-backed apply is finished or discarded and its process
  tree is stopped
- **THEN** the recorded session id is aborted and deleted, and a deletion
  failure keeps a retryable record instead of reporting cleanup complete

### Requirement: Supervisor lifetime

A supervisor SHALL end when its apply is finished, when its child is gone and no
turn can complete, or when it is asked to stop. It SHALL terminate its complete
child tree including detached PTY/test descendants within one shutdown budget,
SHALL NOT wait for an open turn, and a removed apply state SHALL NOT make it
crash.

#### Scenario: Finish during a lost turn

- **WHEN** the operator finishes an apply whose prompt is unanswered
- **THEN** the supervisor and its child end within the shutdown budget

#### Scenario: State removed

- **WHEN** the apply state was removed before the supervisor stops
- **THEN** the supervisor logs this, closes its child and exits without an error

#### Scenario: Detached descendants are stopped

- **WHEN** the ACP child spawned a detached PTY daemon or test shell that
  outlived the turn
- **THEN** shutdown terminates that owned process tree and records any survivor
  it could not stop

#### Scenario: Failed or cancelled turn reaps test processes

- **WHEN** an ACP turn fails, times out or is cancelled after leaving a
  detached test process
- **THEN** the supervisor reaps that owned test tree before reporting the
  settled state

#### Scenario: Stop is verified

- **WHEN** the supervisor is stopped through the control socket or a signal
- **THEN** the runtime waits for exit and verifies no owned process remains
  before callers treat the stop as complete
