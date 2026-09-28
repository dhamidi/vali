import {
  Action,
  ActionPanel,
  Alert,
  confirmAlert,
  Detail,
  Keyboard,
  LaunchProps,
  List,
  closeMainWindow,
  showToast,
  Toast,
} from "@raycast/api";
import { useCallback, useEffect, useRef, useState } from "react";
import { PendingList } from "./pending-list";
import { orderPending, Profile, Snapshot, snapshot, vali } from "./vali";

export default function Command(
  props: LaunchProps<{ arguments: { url?: string } }>,
) {
  // Raycast passes "" for an empty optional argument; treat it as absent.
  return (
    <ProfilePicker suppliedURL={props.arguments.url?.trim() || undefined} />
  );
}

export function ProfilePicker(props: {
  suppliedURL?: string;
  initialSelectedID?: string;
}) {
  const { suppliedURL } = props;
  const [data, setData] = useState<Snapshot>();
  const [error, setError] = useState<string>();
  const [selectedID, setSelectedID] = useState(props.initialSelectedID ?? "");
  const [busy, setBusy] = useState(false);
  const acting = useRef(false);
  // Newest first so a freshly clicked link is preselected instead of a stale
  // request left by Escape. A request chosen in the pending list moves to the top.
  const pending = data ? orderPending(data.pending, selectedID) : [];
  const request = pending.find((item) => item.id === selectedID) ?? pending[0];

  const refresh = useCallback(async () => {
    const next = await snapshot();
    setData((previous) =>
      JSON.stringify(previous) === JSON.stringify(next) ? previous : next,
    );
    setError(undefined);
    return next;
  }, []);

  useEffect(() => {
    let disposed = false;
    let timer: NodeJS.Timeout;
    async function poll() {
      try {
        const next = await snapshot();
        if (!disposed && !acting.current) {
          setData((previous) =>
            JSON.stringify(previous) === JSON.stringify(next) ? previous : next,
          );
          setError(undefined);
        }
      } catch (failure) {
        if (!disposed) setError(String(failure));
      } finally {
        if (!disposed) timer = setTimeout(poll, 1000);
      }
    }
    void poll();
    return () => {
      disposed = true;
      clearTimeout(timer);
    };
  }, []);

  async function openProfile(profile: Profile) {
    if (acting.current) return;
    acting.current = true;
    setBusy(true);
    try {
      if (suppliedURL) await vali("open", profile.id, "--url", suppliedURL);
      else if (request) await vali("open", profile.id, "--request", request.id);
      else await vali("open", profile.id, "--window");
      const next = await refresh();
      if (suppliedURL || next.pending.length === 0) await closeMainWindow();
      else
        await showToast({
          style: Toast.Style.Success,
          title: "Links sent to Chrome",
          message: "Choose a profile for the next request.",
        });
    } catch (failure) {
      await showToast({
        style: Toast.Style.Failure,
        title: "Could not open Chrome",
        message: String(failure),
      });
    } finally {
      acting.current = false;
      setBusy(false);
    }
  }

  async function discard() {
    if (!request || acting.current) return;
    acting.current = true;
    try {
      if (
        await confirmAlert({
          title: "Discard this request?",
          message: `${request.urls.length} link(s) will be removed from the queue.`,
          primaryAction: {
            title: "Discard",
            style: Alert.ActionStyle.Destructive,
          },
        })
      ) {
        await vali("discard", request.id);
        await refresh();
      }
    } catch (failure) {
      await showToast({
        style: Toast.Style.Failure,
        title: "Could not discard request",
        message: String(failure),
      });
    } finally {
      acting.current = false;
    }
  }

  if (error) {
    return (
      <Detail
        markdown={`# Vali could not load Chrome profiles\n\n${error}\n\nCheck that Google Chrome is installed and has at least one profile. Pending links remain saved.`}
      />
    );
  }

  const target = suppliedURL ?? request?.urls[0];
  const title = target ? `Open ${target}` : "Open a new Chrome window";
  return (
    <List
      isLoading={!data || busy}
      navigationTitle="Vali · Choose Chrome Profile"
      searchBarPlaceholder="Search profiles by name or email…"
      searchBarAccessory={
        !suppliedURL && data && data.pending.length > 0 ? (
          <List.Dropdown
            tooltip="Pending requests"
            value={request?.id}
            onChange={setSelectedID}
          >
            {pending.map((item) => (
              <List.Dropdown.Item
                key={item.id}
                value={item.id}
                title={`${new URL(item.urls[0]).hostname} · ${item.urls.length} link(s)`}
              />
            ))}
          </List.Dropdown>
        ) : undefined
      }
    >
      <List.EmptyView
        title={
          data?.profiles.length
            ? "No matching profiles"
            : "No Chrome profiles found"
        }
        description={
          data?.profiles.length
            ? "Try another profile name or email."
            : "Create a profile in Google Chrome, then return to Vali."
        }
      />
      <List.Section
        title={title}
        subtitle={
          request && !suppliedURL
            ? `${request.urls.length} link(s) · ${data?.pending.length} pending request(s)`
            : undefined
        }
      >
        {data?.profiles.map((profile) => (
          <List.Item
            key={profile.id}
            title={profile.name}
            subtitle={profile.email}
            keywords={[profile.id, profile.email]}
            icon="vali-forest.png"
            accessories={[{ text: profile.id }]}
            actions={
              <ActionPanel>
                <Action
                  title="Open in This Profile"
                  onAction={() => openProfile(profile)}
                />
                <ActionPanel.Section title="Quick Profile Selection">
                  {data.profiles.slice(0, 9).map((other, number) => (
                    <Action
                      key={other.id}
                      title={`Open in ${other.name}`}
                      shortcut={{
                        modifiers: ["cmd"],
                        key: String(number + 1) as Keyboard.KeyEquivalent,
                      }}
                      onAction={() => openProfile(other)}
                    />
                  ))}
                </ActionPanel.Section>
                {request && !suppliedURL ? (
                  <ActionPanel.Section>
                    <Action
                      title="Discard Request"
                      style={Action.Style.Destructive}
                      shortcut={{ modifiers: ["cmd"], key: "backspace" }}
                      onAction={discard}
                    />
                    <Action.Push
                      title="Show Pending Links"
                      shortcut={{ modifiers: ["cmd"], key: "l" }}
                      target={
                        <PendingList
                          selectedID={request.id}
                          onSelect={setSelectedID}
                        />
                      }
                    />
                    <Action.CopyToClipboard
                      title="Copy Pending Links"
                      content={request.urls.join("\n")}
                    />
                  </ActionPanel.Section>
                ) : null}
              </ActionPanel>
            }
          />
        ))}
      </List.Section>
    </List>
  );
}
