import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";

const execute = promisify(execFile);
const binary = join(homedir(), "Applications/Vali.app/Contents/MacOS/Vali");

export interface Profile {
  id: string;
  name: string;
  email: string;
}

export interface PendingRequest {
  id: string;
  urls: string[];
}

export interface Snapshot {
  profiles: Profile[];
  pending: PendingRequest[];
}

export async function vali(...args: string[]): Promise<string> {
  try {
    const { stdout } = await execute(binary, args, {
      maxBuffer: 8 * 1024 * 1024,
    });
    return stdout;
  } catch (error) {
    const failure = error as NodeJS.ErrnoException & { stderr?: string };
    if (failure.code === "ENOENT") {
      throw new Error(
        "Install Vali.app in ~/Applications. Run mise run install from the Vali repository.",
      );
    }
    // execFile's default error includes its arguments, which can contain private URLs.
    throw new Error(
      failure.stderr?.trim() || "Vali could not complete the command.",
    );
  }
}

export async function snapshot(): Promise<Snapshot> {
  return JSON.parse(await vali("snapshot")) as Snapshot;
}
