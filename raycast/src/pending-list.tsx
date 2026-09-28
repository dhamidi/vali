import {
  Action,
  ActionPanel,
  Alert,
  confirmAlert,
  Icon,
  Keyboard,
  List,
  showToast,
  Toast,
  useNavigation,
} from "@raycast/api";
import { ProfilePicker } from "./pick-profile";
import { useCallback, useEffect, useState } from "react";
import {
  createdDate,
  orderPending,
  PendingRequest,
  snapshot,
  vali,
} from "./vali";

// Markdown link whose target survives parentheses and spaces in the URL.
function markdownLink(url: string): string {
  const text = url.replace(/[\\`*_[\]<>]/g, (c) => "\\" + c);
  const target = url.replace(/[<>\s]/g, encodeURIComponent);
  return `[${text}](<${target}>)`;
}

// Nested under the profile chooser, onSelect returns the choice to it.
// As a top-level command, choosing a request pushes a profile chooser instead.
export function PendingList(props: {
  selectedID?: string;
  onSelect?: (id: string) => void;
}) {
  const { pop, push } = useNavigation();
  const [pending, setPending] = useState<PendingRequest[]>();

  const refresh = useCallback(async () => {
    const next = (await snapshot()).pending;
    setPending(next);
    return next;
  }, []);

  useEffect(() => {
    refresh().catch(async (failure) => {
      await showToast({
        style: Toast.Style.Failure,
        title: "Could not load pending links",
        message: String(failure),
      });
    });
  }, [refresh]);

  async function run(title: string, body: () => Promise<void>) {
    try {
      await body();
      const next = await refresh();
      if (next.length === 0 && props.onSelect) pop();
    } catch (failure) {
      await showToast({
        style: Toast.Style.Failure,
        title,
        message: String(failure),
      });
      await refresh().catch(() => undefined);
    }
  }

  function select(item: PendingRequest) {
    if (props.onSelect) {
      props.onSelect(item.id);
      pop();
    } else {
      push(<ProfilePicker initialSelectedID={item.id} />, () => {
        void refresh().catch(() => undefined);
      });
    }
  }

  function discard(item: PendingRequest) {
    return run("Could not discard request", async () => {
      await vali("discard", item.id);
    });
  }

  async function clear() {
    if (!pending?.length) return;
    const confirmed = await confirmAlert({
      title: "Clear all pending requests?",
      message: `${pending.length} request(s) will be removed from the queue.`,
      primaryAction: {
        title: "Clear All",
        style: Alert.ActionStyle.Destructive,
      },
    });
    if (!confirmed) return;
    // Remove only the requests shown here; links that arrive meanwhile stay.
    const ids = pending.map((item) => item.id);
    await run("Could not clear pending requests", async () => {
      for (const id of ids) await vali("discard", id);
    });
  }

  const ordered = pending ? orderPending(pending, props.selectedID) : [];
  return (
    <List
      isLoading={!pending}
      isShowingDetail={ordered.length > 0}
      navigationTitle="Vali · Pending Links"
      searchBarPlaceholder="Search pending links…"
    >
      <List.EmptyView
        title="No pending links"
        description="Links you open while Vali is the default browser appear here."
      />
      {ordered.map((item) => (
        <List.Item
          key={item.id}
          title={new URL(item.urls[0]).hostname}
          keywords={item.urls}
          icon={item.id === props.selectedID ? Icon.CheckCircle : Icon.Link}
          accessories={[
            { text: `${item.urls.length}`, tooltip: "Links in this request" },
            { date: createdDate(item) },
          ]}
          detail={
            <List.Item.Detail
              markdown={item.urls.map(markdownLink).join("\n\n")}
            />
          }
          actions={
            <ActionPanel>
              <Action
                title="Choose This Request"
                icon={Icon.ArrowRight}
                onAction={() => select(item)}
              />
              <Action
                title="Discard Request"
                icon={Icon.Trash}
                style={Action.Style.Destructive}
                shortcut={Keyboard.Shortcut.Common.Remove}
                onAction={() => discard(item)}
              />
              <Action
                title="Clear All Requests"
                icon={Icon.XMarkCircle}
                style={Action.Style.Destructive}
                shortcut={Keyboard.Shortcut.Common.RemoveAll}
                onAction={clear}
              />
              <Action.CopyToClipboard
                title="Copy Links"
                content={item.urls.join("\n")}
              />
            </ActionPanel>
          }
        />
      ))}
    </List>
  );
}
