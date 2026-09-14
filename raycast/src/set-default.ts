import { showToast, Toast } from "@raycast/api";
import { vali } from "./vali";

export default async function Command() {
  const toast = await showToast({
    style: Toast.Style.Animated,
    title: "Waiting for macOS approval",
  });
  try {
    await vali("set-default");
    toast.style = Toast.Style.Success;
    toast.title = "Vali is the default browser";
  } catch (error) {
    toast.style = Toast.Style.Failure;
    toast.title = "Could not change the default browser";
    toast.message = String(error);
  }
}
