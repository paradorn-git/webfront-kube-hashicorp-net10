---
name: task-governance
description: >-
  Standard task execution workflow for this repository. Use on every task to
  assign a unique log_id, maintain a Checklist, execute Testing, collect
  Evidence, record Issues/Resolutions/Learning in docs/work-logs/, and obtain
  user Approval before closing the task.
---

# Task Governance Workflow

Use this workflow for every task in the workspace so all work is traceable, verified, approved, and captured for future learning.

## Step 1: Initialize `log_id` & Checklist

1. Check `docs/work-logs/` for existing files matching today's date (`LOG-YYYYMMDD-*.md`).
2. Assign the next sequential `log_id` in the format `LOG-YYYYMMDD-NNN` (e.g., `LOG-20261219-001`).
3. Define the task's **Checklist** covering requirements, implementation, testing, evidence, logging, and approval.
4. Before starting high-impact or irreversible changes (e.g., schema/security/infra changes or destructive commands), ask the user for pre-execution approval if needed.

## Step 2: Execute & Track Issues in Real Time

While implementing the task, keep track of every issue or unexpected behavior encountered:
- **Symptom**: What failed or behaved unexpectedly (exact error message/code).
- **Root Cause**: Why it happened.
- **Resolution**: Exact fix applied.
- **Learning**: What to do or avoid in future tasks.

## Step 3: Testing & Evidence Gathering

After the final edit:
1. Run the relevant verification/tests (e.g., `dotnet build`, `dotnet test`, linter, script check, or file/config validation).
2. Capture concrete **Evidence**:
   - Exact command(s) executed and exit codes
   - Key output lines / test pass counts
   - File paths created or modified
   - Screenshots or browser verification links (if UI-related)
3. Update all **Checklist** items (`[x]` passed, `[-]` N/A with reason).

## Step 4: Write the Work Log (`docs/work-logs/`)

1. Copy/follow the structure of [docs/work-logs/_template.md](../../../docs/work-logs/_template.md).
2. Save the log file at `docs/work-logs/<log_id>-<short-slug>.md`.
3. Fill in all sections:
   - Frontmatter (`log_id`, `date`, `title`, `status`, `approved_by`, `approved_at`)
   - `## 1. Checklist`
   - `## 2. Testing`
   - `## 3. Evidence`
   - `## 4. Issues & Resolutions`
   - `## 5. Learning (สำหรับอนาคต)`
   - `## 6. Approval` (initially `Pending`)
4. Update the index table in [docs/work-logs/README.md](../../../docs/work-logs/README.md) if applicable.

## Step 5: Approval Gate (Before Closing Task)

1. Present a concise summary to the user including:
   - `log_id` and link to the work log file
   - Checklist status
   - Testing results
   - Key Evidence
   - Issues & Learnings summary
   - Explicit **Approval** request (`Approved: Pending — กรุณายืนยัน Approve เพื่อปิดงาน`)
2. When the user replies with approval (e.g., "Approve", "OK", "ผ่าน"), update the work log's `status`, `approved_by`, `approved_at`, and `## 6. Approval` section to `Approved`.
