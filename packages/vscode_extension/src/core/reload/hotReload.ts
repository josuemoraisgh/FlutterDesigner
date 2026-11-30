import { Disposable, Event, waitForEvent } from '../events';
import { Logger } from '../logger';
import { VmEvent, VmService } from '../vmService/vmServiceClient';

/** Triggers hot reload / restart of the running app. */
export interface HotReloader {
  reload(reason?: string): Promise<void>;
  restart(): Promise<void>;
}

/**
 * Uses the `reloadSources` / `hotRestart` services that `flutter_tools`
 * registers on the VM service (the same mechanism DevTools uses). Works for
 * any `flutter run`/IDE session, without depending on a VS Code debug session.
 */
export class VmServiceHotReloader implements HotReloader, Disposable {
  private readonly services = new Map<string, string>();
  private subscription: Disposable | undefined;

  constructor(
    private readonly vm: VmService,
    private readonly isolateId: () => string | undefined,
    private readonly logger: Logger,
  ) {}

  async init(): Promise<void> {
    this.subscription = this.vm.onEvent('Service')((e: VmEvent) => {
      if (e.kind === 'ServiceRegistered' && e.service && e.method) this.services.set(e.service, e.method);
      if (e.kind === 'ServiceUnregistered' && e.service) this.services.delete(e.service);
    });
    // Subscribing replays ServiceRegistered for already-registered services.
    await this.vm.streamListen('Service');
  }

  private async serviceMethod(name: string): Promise<string> {
    for (let i = 0; i < 20 && !this.services.has(name); i++) await new Promise((r) => setTimeout(r, 100));
    const method = this.services.get(name);
    if (!method) throw new Error(`The Flutter tool did not register the "${name}" service (is the app running in debug mode?)`);
    return method;
  }

  async reload(reason = 'designer'): Promise<void> {
    const isolateId = this.isolateId();
    if (!isolateId) throw new Error('No isolate to reload');
    this.logger.trace(`hot reload (${reason})`);
    await this.vm.call(await this.serviceMethod('reloadSources'), { isolateId });
  }

  async restart(): Promise<void> {
    await this.vm.call(await this.serviceMethod('hotRestart'), {});
  }

  dispose(): void {
    this.subscription?.dispose();
  }
}

/**
 * Makes "edit → save → reload" exactly-once:
 * an editor integration (Dart-Code's hot-reload-on-save) may already reload
 * after our save, so we first wait briefly for the runtime's `reassembled`
 * event and only trigger a reload ourselves when none happened.
 */
export class ReloadCoordinator {
  constructor(
    private readonly reloader: HotReloader,
    private readonly reassembled: Event<unknown>,
    private readonly logger: Logger,
    private readonly waitForOnSaveReloadMs: () => number,
    private readonly reloadTimeoutMs = 30000,
    /**
     * False when the runtime cannot report reassembles (basic mode): the
     * `reloadSources` service / DAP request only returns after flutter_tools
     * reassembled the app, so completion of the call is the signal.
     */
    private readonly hasReassembleEvents: () => boolean = () => true,
  ) {}

  /** Call right after saving; resolves when the app shows the new code. */
  async afterSave(): Promise<'observed' | 'triggered'> {
    const wait = this.waitForOnSaveReloadMs();
    if (wait > 0) {
      try {
        await waitForEvent(this.reassembled, () => true, wait, 'on-save reload');
        return 'observed';
      } catch {
        // Nobody reloaded on save: do it ourselves.
      }
    }
    await this.reloadAndWait();
    return 'triggered';
  }

  async reloadAndWait(): Promise<void> {
    if (!this.hasReassembleEvents()) {
      await this.reloader.reload('designer edit');
      this.logger.trace('reload complete (call returned)');
      return;
    }
    const done = waitForEvent(this.reassembled, () => true, this.reloadTimeoutMs, 'reassemble after reload');
    try {
      await this.reloader.reload('designer edit');
    } catch (error) {
      done.catch(() => undefined);
      throw error;
    }
    await done;
    this.logger.trace('reload complete');
  }

  restart(): Promise<void> {
    return this.reloader.restart();
  }
}
