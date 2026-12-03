import { Component, inject, OnInit } from '@angular/core';
import { CommonModule } from '@angular/common';
import { TableService } from '../../core/services/table.service';

@Component({
  selector: 'app-admin-tables',
  standalone: true,
  imports: [CommonModule],
  template: `
    <section class="mx-auto max-w-4xl space-y-5">
      <header class="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p class="text-xs font-bold uppercase tracking-wider text-primary">Salón</p>
          <h1 class="mt-1 text-2xl font-extrabold text-on-surface">Administrar mesas</h1>
          <p class="mt-1 text-sm text-on-surface-variant">
            Agrega mesas para el salón o retira las que ya no uses. Los pedidos anteriores se conservan.
          </p>
        </div>
        <button
          type="button"
          (click)="addTable()"
          [disabled]="tableService.isLoading()"
          class="rounded-xl bg-primary-container px-4 py-2.5 text-xs font-bold text-white shadow-sm transition hover:bg-primary disabled:cursor-wait disabled:opacity-50"
        >
          {{ tableService.isLoading() ? 'Actualizando...' : 'Agregar mesa' }}
        </button>
      </header>

      @if (tableService.loadError()) {
        <div role="alert" class="rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">
          <p>{{ tableService.loadError() }}</p>
          <button type="button" (click)="loadTables()" class="mt-2 font-bold underline">Reintentar</button>
        </div>
      }

      <section class="overflow-hidden rounded-2xl border border-outline-variant/40 bg-white shadow-xs">
        <div class="flex items-center justify-between border-b border-outline-variant/30 px-5 py-4">
          <h2 class="text-sm font-bold text-on-surface">Mesas activas</h2>
          <span class="rounded-full bg-surface-container px-2.5 py-1 text-xs font-bold text-on-surface-variant">
            {{ tableService.tables().length }}
          </span>
        </div>

        @if (tableService.isLoading() && tableService.tables().length === 0) {
          <p class="p-6 text-sm text-outline">Cargando mesas...</p>
        } @else if (tableService.tables().length === 0) {
          <p class="p-6 text-sm text-on-surface-variant">Todavía no hay mesas activas. Agrega la primera cuando la necesites.</p>
        } @else {
          <div class="divide-y divide-outline-variant/20">
            @for (table of tableService.tables(); track table.id) {
              <div class="flex flex-wrap items-center justify-between gap-3 px-5 py-4">
                <div class="flex items-center gap-3">
                  <span class="material-symbols-outlined text-2xl text-primary">table_restaurant</span>
                  <div>
                    <p class="text-sm font-bold text-on-surface">Mesa {{ table.table_number }}</p>
                    <p class="text-xs" [ngClass]="table.status === 'occupied' ? 'text-blue-700' : 'text-emerald-700'">
                      {{ table.status === 'occupied' ? 'Tiene un pedido activo' : 'Disponible' }}
                    </p>
                  </div>
                </div>
                <button
                  type="button"
                  (click)="removeTable(table.id, table.table_number)"
                  [disabled]="table.status === 'occupied' || tableService.isLoading()"
                  [title]="table.status === 'occupied' ? 'Finaliza el pedido antes de retirar esta mesa' : 'Retirar mesa'"
                  class="rounded-lg border border-rose-200 px-3 py-2 text-xs font-bold text-rose-700 transition hover:bg-rose-50 disabled:cursor-not-allowed disabled:opacity-40"
                >
                  Retirar mesa
                </button>
              </div>
            }
          </div>
        }
      </section>
    </section>
  `,
})
export class AdminTablesComponent implements OnInit {
  readonly tableService = inject(TableService);

  async ngOnInit(): Promise<void> {
    await this.loadTables();
  }

  async loadTables(): Promise<void> {
    await this.tableService.loadTables();
  }

  async addTable(): Promise<void> {
    await this.tableService.addTable();
  }

  async removeTable(id: string, tableNumber: number): Promise<void> {
    if (!confirm(`¿Retirar la Mesa ${tableNumber}? Los pedidos anteriores se conservarán.`)) return;
    await this.tableService.removeTable(id);
  }
}
