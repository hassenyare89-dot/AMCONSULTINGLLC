import { useState } from "react";
import { createFileRoute } from "@tanstack/react-router";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetHeader,
  SheetTitle,
} from "@/components/ui/sheet";
import {
  ConfirmButton,
  EmptyState,
  ErrorState,
  LoadingState,
  PageHeader,
  Panel,
  StatusBadge,
  inputCls,
} from "@/components/admin/kit";
import {
  ROLE_DESCRIPTIONS,
  ROLE_LABELS,
  ROLE_PERMISSIONS,
  type Role,
} from "@/lib/shared/permissions";
import { fmtDateTime, useRpc, useRpcMutation } from "@/lib/admin/rpc";
import { useAdminSession, useCan } from "@/lib/admin/session";
import { cn } from "@/lib/utils";

export const Route = createFileRoute("/_authenticated/admin/users")({ component: UsersPage });

/** Maps invitation status values to display text and badge colour. */
const INVITE_STATUS_LABELS: Record<string, { label: string; colour: string }> = {
  active:   { label: "Active",    colour: "text-green-700 bg-green-50 border-green-200" },
  verified: { label: "Verified",  colour: "text-blue-700 bg-blue-50 border-blue-200" },
  sent:     { label: "Sent",      colour: "text-sky-700 bg-sky-50 border-sky-200" },
  pending:  { label: "Pending",   colour: "text-yellow-700 bg-yellow-50 border-yellow-200" },
  failed:   { label: "Failed",    colour: "text-red-700 bg-red-50 border-red-200" },
  expired:  { label: "Expired",   colour: "text-gray-600 bg-gray-50 border-gray-200" },
  revoked:  { label: "Revoked",   colour: "text-gray-600 bg-gray-50 border-gray-200" },
};

function InviteStatusChip({ status }: { status: string }) {
  const s = INVITE_STATUS_LABELS[status] ?? { label: status, colour: "text-gray-600 bg-gray-50 border-gray-200" };
  return (
    <span className={cn("inline-block rounded border px-2 py-0.5 text-xs font-medium", s.colour)}>
      {s.label}
    </span>
  );
}

function UsersPage() {
  const can = useCan();
  const me = useAdminSession();
  const q = useRpc<{ staff: any[]; assignableRoles: Role[] }>("users.list");
  const qi = useRpc<any[]>("users.invitations");
  const [inviting, setInviting] = useState(false);
  const [editing, setEditing] = useState<any | null>(null);

  const pendingInvitations = (qi.data ?? []).filter(
    (i) => !["active"].includes(i.inviteStatus),
  );

  return (
    <>
      <PageHeader
        title="User Management"
        description="Only authorised administrators can invite staff. Public sign-up is disabled. Super Admin and Admin roles can only be granted by a Super Admin."
        actions={
          can("users.manage") && (
            <Button
              className="bg-navy text-white hover:bg-navy/90"
              onClick={() => setInviting(true)}
            >
              Invite staff member
            </Button>
          )
        }
      />

      {/* Active staff table */}
      <Panel>
        {q.isLoading ? (
          <LoadingState />
        ) : q.error ? (
          <ErrorState error={q.error} />
        ) : !q.data!.staff.length ? (
          <EmptyState title="No staff yet" />
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <caption className="sr-only">Staff accounts</caption>
              <thead className="text-left text-xs uppercase text-muted-foreground">
                <tr>
                  {["Name", "Email", "Roles", "Account", "Email verified", "Last sign-in", ""].map(
                    (h, i) => (
                      <th key={i} scope="col" className="px-2 py-2">
                        {h || <span className="sr-only">Actions</span>}
                      </th>
                    ),
                  )}
                </tr>
              </thead>
              <tbody>
                {q.data!.staff.map((u) => (
                  <tr key={u.user_id} className="border-t border-border">
                    <td className="px-2 py-2 font-medium text-navy">
                      {u.full_name ?? "—"}
                      {u.user_id === me.userId && (
                        <span className="ml-1 text-xs text-muted-foreground">(you)</span>
                      )}
                    </td>
                    <td className="px-2 py-2">{u.email}</td>
                    <td className="px-2 py-2">
                      {u.roles.map((r: Role) => ROLE_LABELS[r] ?? r).join(", ") || "—"}
                    </td>
                    <td className="px-2 py-2">
                      <StatusBadge value={u.active === false ? "inactive" : "active"} />
                    </td>
                    <td className="px-2 py-2">
                      {u.email_verified_at ? (
                        <span className="text-xs text-green-700">✓ Verified</span>
                      ) : (
                        <span className="text-xs text-muted-foreground">Not verified</span>
                      )}
                    </td>
                    <td className="px-2 py-2 text-muted-foreground">
                      {fmtDateTime(u.last_login_at)}
                    </td>
                    <td className="px-2 py-2 text-right">
                      {can("users.manage") && (
                        <Button size="sm" variant="ghost" onClick={() => setEditing(u)}>
                          Manage
                        </Button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Panel>

      {/* Pending invitations */}
      {(qi.data !== undefined || qi.isLoading) && (
        <Panel title="Pending invitations" className="mt-4">
          {qi.isLoading ? (
            <LoadingState />
          ) : qi.error ? (
            <ErrorState error={qi.error} />
          ) : !pendingInvitations.length ? (
            <EmptyState title="No pending invitations" />
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <caption className="sr-only">Pending staff invitations</caption>
                <thead className="text-left text-xs uppercase text-muted-foreground">
                  <tr>
                    {["Name", "Email", "Roles", "Status", "Expires", "Delivery", ""].map(
                      (h, i) => (
                        <th key={i} scope="col" className="px-2 py-2">
                          {h || <span className="sr-only">Actions</span>}
                        </th>
                      ),
                    )}
                  </tr>
                </thead>
                <tbody>
                  {pendingInvitations.map((inv: any) => (
                    <InvitationRow key={inv.user_id} inv={inv} canManage={can("users.manage")} />
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Panel>
      )}

      <Panel title="Role reference" className="mt-4">
        <ul className="grid gap-3 text-sm md:grid-cols-2">
          {(Object.keys(ROLE_LABELS) as Role[]).map((r) => (
            <li key={r}>
              <strong className="text-navy">{ROLE_LABELS[r]}</strong> — {ROLE_DESCRIPTIONS[r]}{" "}
              <span className="text-xs text-muted-foreground">
                ({ROLE_PERMISSIONS[r].length} permissions)
              </span>
            </li>
          ))}
        </ul>
      </Panel>

      <Sheet open={inviting} onOpenChange={setInviting}>
        <SheetContent className="w-full overflow-y-auto sm:max-w-lg">
          {inviting && q.data && (
            <InviteForm roles={q.data.assignableRoles} onDone={() => setInviting(false)} />
          )}
        </SheetContent>
      </Sheet>
      <Sheet open={Boolean(editing)} onOpenChange={(o) => !o && setEditing(null)}>
        <SheetContent className="w-full overflow-y-auto sm:max-w-lg">
          {editing && q.data && (
            <ManageUser
              user={editing}
              roles={q.data.assignableRoles}
              isSelf={editing.user_id === me.userId}
              onDone={() => setEditing(null)}
            />
          )}
        </SheetContent>
      </Sheet>
    </>
  );
}

function InvitationRow({ inv, canManage }: { inv: any; canManage: boolean }) {
  const resend = useRpcMutation("users.resendInvite", {
    invalidate: ["users.invitations", "users.list"],
    success: "Invitation resent successfully",
  });
  const revoke = useRpcMutation("users.revokeInvite", {
    invalidate: ["users.invitations", "users.list"],
    success: "Invitation revoked",
  });
  const canResend = !["active", "verified", "revoked"].includes(inv.inviteStatus);
  const canRevoke = !["active", "verified", "revoked", "expired"].includes(inv.inviteStatus);

  return (
    <tr className="border-t border-border">
      <td className="px-2 py-2 font-medium text-navy">{inv.full_name ?? "—"}</td>
      <td className="px-2 py-2">{inv.email}</td>
      <td className="px-2 py-2 text-xs text-muted-foreground">
        {/* roles not in this query; shown in Manage sheet */}—
      </td>
      <td className="px-2 py-2">
        <InviteStatusChip status={inv.inviteStatus} />
      </td>
      <td className="px-2 py-2 text-xs text-muted-foreground">
        {inv.token_expires_at ? fmtDateTime(inv.token_expires_at) : "—"}
      </td>
      <td className="px-2 py-2 text-xs text-muted-foreground">
        {inv.last_delivery_status ? (
          <span className={inv.last_delivery_status === "failed" ? "text-red-600" : ""}>
            {inv.last_delivery_status}
          </span>
        ) : (
          "—"
        )}
      </td>
      <td className="px-2 py-2 text-right">
        {canManage && (
          <div className="flex justify-end gap-1">
            {canResend && (
              <Button
                size="sm"
                variant="outline"
                disabled={resend.isPending}
                onClick={() => resend.mutate({ userId: inv.user_id })}
              >
                Resend
              </Button>
            )}
            {canRevoke && (
              <ConfirmButton
                size="sm"
                variant="ghost"
                title="Revoke this invitation?"
                description="The invitation link will immediately stop working. The user record is kept."
                confirmLabel="Revoke"
                onConfirm={() => revoke.mutateAsync({ userId: inv.user_id })}
              >
                Revoke
              </ConfirmButton>
            )}
          </div>
        )}
        {(resend.error || revoke.error) && (
          <p className="mt-1 text-xs text-destructive">
            {(resend.error ?? revoke.error)?.message}
          </p>
        )}
      </td>
    </tr>
  );
}

function RoleChecks({
  roles,
  value,
  onChange,
}: {
  roles: Role[];
  value: string[];
  onChange: (v: string[]) => void;
}) {
  return (
    <fieldset className="space-y-2">
      <legend className="text-sm font-medium">Roles</legend>
      {(Object.keys(ROLE_LABELS) as Role[]).map((r) => (
        <label
          key={r}
          className={cn("flex items-start gap-2 text-sm", !roles.includes(r) && "opacity-50")}
        >
          <input
            type="checkbox"
            className="mt-1"
            disabled={!roles.includes(r)}
            checked={value.includes(r)}
            onChange={(e) =>
              onChange(e.target.checked ? [...value, r] : value.filter((x) => x !== r))
            }
          />
          <span>
            <strong>{ROLE_LABELS[r]}</strong>
            <span className="block text-xs text-muted-foreground">{ROLE_DESCRIPTIONS[r]}</span>
          </span>
        </label>
      ))}
    </fieldset>
  );
}

function InviteForm({ roles, onDone }: { roles: Role[]; onDone: () => void }) {
  const [f, setF] = useState({ email: "", fullName: "", title: "", roles: [] as string[] });
  const invite = useRpcMutation<{ emailed: boolean; emailStatus: string }>("users.invite", {
    invalidate: ["users.", "users.invitations"],
    success: "Invitation sent",
    onSuccess: onDone,
  });
  return (
    <form
      className="space-y-4"
      onSubmit={(e) => {
        e.preventDefault();
        invite.mutate(f);
      }}
    >
      <SheetHeader>
        <SheetTitle>Invite staff member</SheetTitle>
        <SheetDescription>
          They'll receive a branded email with a secure 24-hour activation link to set a password
          and enrol two-step verification.
        </SheetDescription>
      </SheetHeader>
      {(["email", "fullName", "title"] as const).map((k) => (
        <div key={k}>
          <Label htmlFor={`inv-${k}`}>
            {{ email: "Email address *", fullName: "Full name", title: "Job title" }[k]}
          </Label>
          <input
            id={`inv-${k}`}
            type={k === "email" ? "email" : "text"}
            required={k === "email"}
            className={cn(inputCls, "mt-1")}
            value={f[k]}
            onChange={(e) => setF({ ...f, [k]: e.target.value })}
          />
        </div>
      ))}
      <RoleChecks roles={roles} value={f.roles} onChange={(r) => setF({ ...f, roles: r })} />
      {invite.error && (
        <p role="alert" className="text-sm text-destructive">
          {invite.error.message}
        </p>
      )}
      <Button
        type="submit"
        disabled={invite.isPending || !f.roles.length}
        className="bg-navy text-white hover:bg-navy/90"
      >
        {invite.isPending ? "Sending…" : "Send invitation"}
      </Button>
    </form>
  );
}

function ManageUser({
  user,
  roles,
  isSelf,
  onDone,
}: {
  user: any;
  roles: Role[];
  isSelf: boolean;
  onDone: () => void;
}) {
  const [selected, setSelected] = useState<string[]>(user.roles);
  const [showHistory, setShowHistory] = useState(false);
  const setRoles = useRpcMutation("users.setRoles", {
    invalidate: ["users."],
    success: "Roles updated",
    onSuccess: onDone,
  });
  const setActive = useRpcMutation("users.setActive", {
    invalidate: ["users."],
    success: "Account updated",
    onSuccess: onDone,
  });
  const resetMfa = useRpcMutation("users.resetMfa", {
    invalidate: ["users."],
    success: "Two-step verification reset — they'll re-enrol at next sign-in",
  });
  const historyQ = useRpc<{ events: any[] }>(
    "users.deliveryHistory",
    { userId: user.user_id },
    { enabled: showHistory },
  );

  return (
    <div className="space-y-5">
      <SheetHeader>
        <SheetTitle>{user.full_name ?? user.email}</SheetTitle>
        <SheetDescription>{user.email}</SheetDescription>
      </SheetHeader>

      {/* Account status row */}
      <div className="flex flex-wrap gap-3 text-sm">
        <span>
          <span className="text-muted-foreground">Account: </span>
          <StatusBadge value={user.active === false ? "inactive" : "active"} />
        </span>
        <span>
          <span className="text-muted-foreground">Email: </span>
          {user.email_verified_at ? (
            <span className="text-xs font-medium text-green-700">✓ Verified</span>
          ) : (
            <span className="text-xs text-muted-foreground">Not verified</span>
          )}
        </span>
        {user.last_login_at && (
          <span>
            <span className="text-muted-foreground">Last sign-in: </span>
            <span className="text-xs">{fmtDateTime(user.last_login_at)}</span>
          </span>
        )}
      </div>

      <RoleChecks roles={roles} value={selected} onChange={setSelected} />
      {setRoles.error && (
        <p role="alert" className="text-sm text-destructive">
          {setRoles.error.message}
        </p>
      )}
      <Button
        onClick={() => setRoles.mutate({ userId: user.user_id, roles: selected })}
        disabled={setRoles.isPending}
      >
        Save roles
      </Button>

      {!isSelf && (
        <div className="border-t pt-4 space-y-3">
          {user.active === false ? (
            <Button
              variant="outline"
              onClick={() => setActive.mutate({ userId: user.user_id, active: true })}
            >
              Reactivate account
            </Button>
          ) : (
            <ConfirmButton
              variant="destructive"
              title="Deactivate this account?"
              description="They are signed out immediately and can no longer access AMCMS. Records they created are kept."
              confirmLabel="Deactivate"
              onConfirm={() => setActive.mutateAsync({ userId: user.user_id, active: false })}
            >
              Deactivate account
            </ConfirmButton>
          )}
          {setActive.error && (
            <p role="alert" className="text-sm text-destructive">
              {setActive.error.message}
            </p>
          )}
          <ConfirmButton
            variant="outline"
            title="Reset two-step verification?"
            description="Use this when they've lost their authenticator. They're signed out and must set up a new authenticator at next sign-in. Super admins only."
            confirmLabel="Reset"
            onConfirm={() => resetMfa.mutateAsync({ userId: user.user_id })}
          >
            Reset two-step verification
          </ConfirmButton>
        </div>
      )}

      {/* Email delivery history */}
      <div className="border-t pt-4">
        <Button
          variant="ghost"
          size="sm"
          className="text-xs"
          onClick={() => setShowHistory((v) => !v)}
        >
          {showHistory ? "Hide" : "Show"} email delivery history
        </Button>
        {showHistory && (
          <div className="mt-3">
            {historyQ.isLoading ? (
              <LoadingState />
            ) : historyQ.error ? (
              <ErrorState error={historyQ.error} />
            ) : !historyQ.data?.events.length ? (
              <p className="text-sm text-muted-foreground">No email delivery events found.</p>
            ) : (
              <table className="w-full text-xs">
                <thead className="text-left text-muted-foreground uppercase">
                  <tr>
                    <th className="py-1 pr-2">Template</th>
                    <th className="py-1 pr-2">Status</th>
                    <th className="py-1">Sent</th>
                  </tr>
                </thead>
                <tbody>
                  {historyQ.data.events.map((ev: any, i: number) => (
                    <tr key={i} className="border-t border-border">
                      <td className="py-1 pr-2 text-muted-foreground">{ev.template}</td>
                      <td
                        className={cn(
                          "py-1 pr-2 font-medium",
                          ev.status === "sent"
                            ? "text-green-700"
                            : ev.status === "failed"
                              ? "text-red-600"
                              : "text-muted-foreground",
                        )}
                      >
                        {ev.status}
                        {ev.error && (
                          <span
                            className="ml-1 font-normal text-muted-foreground"
                            title={ev.error}
                          >
                            (!)
                          </span>
                        )}
                      </td>
                      <td className="py-1 text-muted-foreground">{fmtDateTime(ev.created_at)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        )}
      </div>
    </div>
  );
}
