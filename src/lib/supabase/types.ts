// AVOID UPDATING THIS FILE DIRECTLY. It is automatically generated.
export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "14.4"
  }
  public: {
    Tables: {
      appointments: {
        Row: {
          clientId: string | null
          created_at: string
          date: string
          description: string | null
          google_synced_at: string | null
          googleEventId: string | null
          id: string
          modality: string | null
          priority: string
          processId: string | null
          responsibleId: string | null
          status: string
          time: string
          title: string
          type: string
          updated_at: string | null
        }
        ComputedFields: never
        Insert: {
          clientId?: string | null
          created_at?: string
          date: string
          description?: string | null
          google_synced_at?: string | null
          googleEventId?: string | null
          id?: string
          modality?: string | null
          priority?: string
          processId?: string | null
          responsibleId?: string | null
          status?: string
          time?: string
          title: string
          type: string
          updated_at?: string | null
        }
        Update: {
          clientId?: string | null
          created_at?: string
          date?: string
          description?: string | null
          google_synced_at?: string | null
          googleEventId?: string | null
          id?: string
          modality?: string | null
          priority?: string
          processId?: string | null
          responsibleId?: string | null
          status?: string
          time?: string
          title?: string
          type?: string
          updated_at?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "appointments_clientId_fkey"
            columns: ["clientId"]
            isOneToOne: false
            referencedRelation: "clients"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "appointments_processId_fkey"
            columns: ["processId"]
            isOneToOne: false
            referencedRelation: "cases"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "appointments_responsibleId_fkey"
            columns: ["responsibleId"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      backup_export_config: {
        Row: {
          created_at: string | null
          id: number
          value: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string | null
          id?: number
          value: string
        }
        Update: {
          created_at?: string | null
          id?: number
          value?: string
        }
        Relationships: []
      }
      backup_logs: {
        Row: {
          created_at: string
          error_message: string | null
          file_name: string
          file_size_bytes: number
          format: string
          id: string
          status: string
          tables_included: string[]
          total_records: number
          trigger_type: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          error_message?: string | null
          file_name: string
          file_size_bytes?: number
          format: string
          id?: string
          status?: string
          tables_included?: string[]
          total_records?: number
          trigger_type?: string
        }
        Update: {
          created_at?: string
          error_message?: string | null
          file_name?: string
          file_size_bytes?: number
          format?: string
          id?: string
          status?: string
          tables_included?: string[]
          total_records?: number
          trigger_type?: string
        }
        Relationships: []
      }
      case_systems: {
        Row: {
          created_at: string
          id: string
          image_url: string | null
          name: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          id?: string
          image_url?: string | null
          name: string
        }
        Update: {
          created_at?: string
          id?: string
          image_url?: string | null
          name?: string
        }
        Relationships: []
      }
      cases: {
        Row: {
          adverseParty: string | null
          alerts: string | null
          classification: string | null
          clientId: string | null
          comarca: string | null
          court: string | null
          court_details: Json | null
          created_at: string
          created_by: string | null
          description: string | null
          documents: NonNullable<Json>
          feeInstallments: number | null
          feePercentage: number | null
          feeType: string | null
          feeValue: number | null
          id: string
          internalNotes: string | null
          isProblematic: boolean
          isRestricted: boolean
          isSpecial: boolean
          last_movement: string | null
          last_sync_at: string | null
          noFees: boolean
          number: string
          parentId: string | null
          position: string | null
          process_name: string | null
          responsibleId: string | null
          startDate: string | null
          state: string | null
          status: string | null
          system: string | null
          type: string | null
          updatedAt: string | null
          value: number
        }
        ComputedFields: never
        Insert: {
          adverseParty?: string | null
          alerts?: string | null
          classification?: string | null
          clientId?: string | null
          comarca?: string | null
          court?: string | null
          court_details?: Json | null
          created_at?: string
          created_by?: string | null
          description?: string | null
          documents?: NonNullable<Json>
          feeInstallments?: number | null
          feePercentage?: number | null
          feeType?: string | null
          feeValue?: number | null
          id?: string
          internalNotes?: string | null
          isProblematic?: boolean
          isRestricted?: boolean
          isSpecial?: boolean
          last_movement?: string | null
          last_sync_at?: string | null
          noFees?: boolean
          number: string
          parentId?: string | null
          position?: string | null
          process_name?: string | null
          responsibleId?: string | null
          startDate?: string | null
          state?: string | null
          status?: string | null
          system?: string | null
          type?: string | null
          updatedAt?: string | null
          value?: number
        }
        Update: {
          adverseParty?: string | null
          alerts?: string | null
          classification?: string | null
          clientId?: string | null
          comarca?: string | null
          court?: string | null
          court_details?: Json | null
          created_at?: string
          created_by?: string | null
          description?: string | null
          documents?: NonNullable<Json>
          feeInstallments?: number | null
          feePercentage?: number | null
          feeType?: string | null
          feeValue?: number | null
          id?: string
          internalNotes?: string | null
          isProblematic?: boolean
          isRestricted?: boolean
          isSpecial?: boolean
          last_movement?: string | null
          last_sync_at?: string | null
          noFees?: boolean
          number?: string
          parentId?: string | null
          position?: string | null
          process_name?: string | null
          responsibleId?: string | null
          startDate?: string | null
          state?: string | null
          status?: string | null
          system?: string | null
          type?: string | null
          updatedAt?: string | null
          value?: number
        }
        Relationships: [
          {
            foreignKeyName: "cases_clientId_fkey"
            columns: ["clientId"]
            isOneToOne: false
            referencedRelation: "clients"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "cases_created_by_fkey"
            columns: ["created_by"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "cases_parentId_fkey"
            columns: ["parentId"]
            isOneToOne: false
            referencedRelation: "cases"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "cases_responsibleId_fkey"
            columns: ["responsibleId"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      clients: {
        Row: {
          address: string | null
          asaas_id: string | null
          birthday: string | null
          captacao: string | null
          cep: string | null
          city: string | null
          classification: string | null
          complement: string | null
          created_at: string
          created_by: string | null
          document: string | null
          email: string | null
          email_na: boolean
          hide_birthday: boolean
          id: string
          isSpecial: boolean
          marital_status: string | null
          name: string
          neighborhood: string | null
          no_email: boolean
          no_phone: boolean
          number: string | null
          observacoes: string | null
          phone: string | null
          phone_na: boolean
          responsibleId: string | null
          state: string | null
          status: string
          street: string | null
          type: string
        }
        ComputedFields: never
        Insert: {
          address?: string | null
          asaas_id?: string | null
          birthday?: string | null
          captacao?: string | null
          cep?: string | null
          city?: string | null
          classification?: string | null
          complement?: string | null
          created_at?: string
          created_by?: string | null
          document?: string | null
          email?: string | null
          email_na?: boolean
          hide_birthday?: boolean
          id?: string
          isSpecial?: boolean
          marital_status?: string | null
          name: string
          neighborhood?: string | null
          no_email?: boolean
          no_phone?: boolean
          number?: string | null
          observacoes?: string | null
          phone?: string | null
          phone_na?: boolean
          responsibleId?: string | null
          state?: string | null
          status?: string
          street?: string | null
          type: string
        }
        Update: {
          address?: string | null
          asaas_id?: string | null
          birthday?: string | null
          captacao?: string | null
          cep?: string | null
          city?: string | null
          classification?: string | null
          complement?: string | null
          created_at?: string
          created_by?: string | null
          document?: string | null
          email?: string | null
          email_na?: boolean
          hide_birthday?: boolean
          id?: string
          isSpecial?: boolean
          marital_status?: string | null
          name?: string
          neighborhood?: string | null
          no_email?: boolean
          no_phone?: boolean
          number?: string | null
          observacoes?: string | null
          phone?: string | null
          phone_na?: boolean
          responsibleId?: string | null
          state?: string | null
          status?: string
          street?: string | null
          type?: string
        }
        Relationships: [
          {
            foreignKeyName: "clients_created_by_fkey"
            columns: ["created_by"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "clients_responsibleId_fkey"
            columns: ["responsibleId"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      document_templates: {
        Row: {
          category: string | null
          created_at: string
          description: string | null
          file_base64: string | null
          file_path: string
          file_size_bytes: number | null
          id: string
          manual_fields: Json | null
          name: string
          updated_at: string | null
        }
        ComputedFields: never
        Insert: {
          category?: string | null
          created_at?: string
          description?: string | null
          file_base64?: string | null
          file_path: string
          file_size_bytes?: number | null
          id?: string
          manual_fields?: Json | null
          name: string
          updated_at?: string | null
        }
        Update: {
          category?: string | null
          created_at?: string
          description?: string | null
          file_base64?: string | null
          file_path?: string
          file_size_bytes?: number | null
          id?: string
          manual_fields?: Json | null
          name?: string
          updated_at?: string | null
        }
        Relationships: []
      }
      lead_interactions: {
        Row: {
          created_at: string
          description: string | null
          fromStage: string | null
          id: string
          leadId: string
          occurredAt: string
          toStage: string | null
          type: string
          userId: string | null
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          description?: string | null
          fromStage?: string | null
          id?: string
          leadId: string
          occurredAt?: string
          toStage?: string | null
          type: string
          userId?: string | null
        }
        Update: {
          created_at?: string
          description?: string | null
          fromStage?: string | null
          id?: string
          leadId?: string
          occurredAt?: string
          toStage?: string | null
          type?: string
          userId?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "lead_interactions_leadId_fkey"
            columns: ["leadId"]
            isOneToOne: false
            referencedRelation: "leads"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "lead_interactions_userId_fkey"
            columns: ["userId"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      leads: {
        Row: {
          ad: string | null
          adset: string | null
          area: string | null
          campaign: string | null
          city: string | null
          convertedAt: string | null
          convertedClientId: string | null
          created_at: string
          created_by: string | null
          email: string | null
          entryDate: string | null
          externalId: string | null
          factDate: string | null
          formId: string | null
          id: string
          internalNotes: string | null
          lastContactAt: string | null
          lostReason: string | null
          name: string
          nextContactAt: string | null
          origin: string | null
          phone: string | null
          priority: string | null
          responsibleId: string | null
          stage: string
          state: string | null
          subject: string | null
          summary: string | null
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          ad?: string | null
          adset?: string | null
          area?: string | null
          campaign?: string | null
          city?: string | null
          convertedAt?: string | null
          convertedClientId?: string | null
          created_at?: string
          created_by?: string | null
          email?: string | null
          entryDate?: string | null
          externalId?: string | null
          factDate?: string | null
          formId?: string | null
          id?: string
          internalNotes?: string | null
          lastContactAt?: string | null
          lostReason?: string | null
          name: string
          nextContactAt?: string | null
          origin?: string | null
          phone?: string | null
          priority?: string | null
          responsibleId?: string | null
          stage?: string
          state?: string | null
          subject?: string | null
          summary?: string | null
          updated_at?: string
        }
        Update: {
          ad?: string | null
          adset?: string | null
          area?: string | null
          campaign?: string | null
          city?: string | null
          convertedAt?: string | null
          convertedClientId?: string | null
          created_at?: string
          created_by?: string | null
          email?: string | null
          entryDate?: string | null
          externalId?: string | null
          factDate?: string | null
          formId?: string | null
          id?: string
          internalNotes?: string | null
          lastContactAt?: string | null
          lostReason?: string | null
          name?: string
          nextContactAt?: string | null
          origin?: string | null
          phone?: string | null
          priority?: string | null
          responsibleId?: string | null
          stage?: string
          state?: string | null
          subject?: string | null
          summary?: string | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "leads_convertedClientId_fkey"
            columns: ["convertedClientId"]
            isOneToOne: false
            referencedRelation: "clients"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "leads_created_by_fkey"
            columns: ["created_by"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "leads_responsibleId_fkey"
            columns: ["responsibleId"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      logs: {
        Row: {
          action: string
          created_at: string
          date: string
          details: string | null
          entity: string
          id: string
          user: string
        }
        ComputedFields: never
        Insert: {
          action: string
          created_at?: string
          date: string
          details?: string | null
          entity: string
          id?: string
          user: string
        }
        Update: {
          action?: string
          created_at?: string
          date?: string
          details?: string | null
          entity?: string
          id?: string
          user?: string
        }
        Relationships: []
      }
      payment_plans: {
        Row: {
          bankAccount: string | null
          clientId: string
          clientInstallmentAmount: number
          clientPercentage: number
          created_at: string
          feeInstallmentAmount: number
          feePercentage: number
          firstDueDate: string
          id: string
          installmentAmount: number
          installmentsCount: number
          notes: string | null
          paymentMethod: string | null
          periodicity: string
          processId: string | null
          status: string
          title: string
          totalAmount: number
          totalClientAmount: number
          totalFeeAmount: number
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          bankAccount?: string | null
          clientId: string
          clientInstallmentAmount?: number
          clientPercentage?: number
          created_at?: string
          feeInstallmentAmount?: number
          feePercentage?: number
          firstDueDate: string
          id?: string
          installmentAmount?: number
          installmentsCount?: number
          notes?: string | null
          paymentMethod?: string | null
          periodicity?: string
          processId?: string | null
          status?: string
          title: string
          totalAmount?: number
          totalClientAmount?: number
          totalFeeAmount?: number
          updated_at?: string
        }
        Update: {
          bankAccount?: string | null
          clientId?: string
          clientInstallmentAmount?: number
          clientPercentage?: number
          created_at?: string
          feeInstallmentAmount?: number
          feePercentage?: number
          firstDueDate?: string
          id?: string
          installmentAmount?: number
          installmentsCount?: number
          notes?: string | null
          paymentMethod?: string | null
          periodicity?: string
          processId?: string | null
          status?: string
          title?: string
          totalAmount?: number
          totalClientAmount?: number
          totalFeeAmount?: number
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "payment_plans_clientId_fkey"
            columns: ["clientId"]
            isOneToOne: false
            referencedRelation: "clients"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "payment_plans_processId_fkey"
            columns: ["processId"]
            isOneToOne: false
            referencedRelation: "cases"
            referencedColumns: ["id"]
          },
        ]
      }
      petitions: {
        Row: {
          category: string
          content: string
          created_at: string
          id: string
          title: string
        }
        ComputedFields: never
        Insert: {
          category: string
          content: string
          created_at?: string
          id?: string
          title: string
        }
        Update: {
          category?: string
          content?: string
          created_at?: string
          id?: string
          title?: string
        }
        Relationships: []
      }
      profiles: {
        Row: {
          avatar_url: string | null
          canViewFinance: boolean
          color: string
          created_at: string
          email: string | null
          id: string
          is_active: boolean
          name: string
          permissions: NonNullable<Json>
          role: string
          role_master_guard: string | null
        }
        ComputedFields: never
        Insert: {
          avatar_url?: string | null
          canViewFinance?: boolean
          color?: string
          created_at?: string
          email?: string | null
          id: string
          is_active?: boolean
          name: string
          permissions?: NonNullable<Json>
          role?: string
          role_master_guard?: string | null
        }
        Update: {
          avatar_url?: string | null
          canViewFinance?: boolean
          color?: string
          created_at?: string
          email?: string | null
          id?: string
          is_active?: boolean
          name?: string
          permissions?: NonNullable<Json>
          role?: string
          role_master_guard?: string | null
        }
        Relationships: []
      }
      settings: {
        Row: {
          appointmentTypes: Json | null
          asaasApiKey: string | null
          asaasApiUrl: string | null
          automationRules: Json | null
          bankAccounts: Json | null
          captacaoOptions: Json | null
          caseOnboardingChecklist: Json | null
          caseStatuses: Json | null
          caseTypes: Json | null
          clientPositions: Json | null
          created_at: string
          expenseTypes: Json | null
          googleCalendarTokens: Json | null
          googleClientId: string | null
          googleClientSecret: string | null
          googleServiceAccount: string | null
          id: string
          lastAsaasSyncAt: string | null
          lastSicoobImportAt: string | null
          leadAreas: Json | null
          leadInteractionTypes: Json | null
          leadOrigins: Json | null
          leadStages: Json | null
          leadSubjects: Json | null
          logoUrl: string | null
          onboardingChecklist: Json | null
          showFinanceDashboard: boolean
          subprocessTypes: Json | null
          taskStatuses: Json | null
          taskTypes: Json | null
          themeColor: string
          transactionCategories: Json | null
        }
        ComputedFields: never
        Insert: {
          appointmentTypes?: Json | null
          asaasApiKey?: string | null
          asaasApiUrl?: string | null
          automationRules?: Json | null
          bankAccounts?: Json | null
          captacaoOptions?: Json | null
          caseOnboardingChecklist?: Json | null
          caseStatuses?: Json | null
          caseTypes?: Json | null
          clientPositions?: Json | null
          created_at?: string
          expenseTypes?: Json | null
          googleCalendarTokens?: Json | null
          googleClientId?: string | null
          googleClientSecret?: string | null
          googleServiceAccount?: string | null
          id?: string
          lastAsaasSyncAt?: string | null
          lastSicoobImportAt?: string | null
          leadAreas?: Json | null
          leadInteractionTypes?: Json | null
          leadOrigins?: Json | null
          leadStages?: Json | null
          leadSubjects?: Json | null
          logoUrl?: string | null
          onboardingChecklist?: Json | null
          showFinanceDashboard?: boolean
          subprocessTypes?: Json | null
          taskStatuses?: Json | null
          taskTypes?: Json | null
          themeColor?: string
          transactionCategories?: Json | null
        }
        Update: {
          appointmentTypes?: Json | null
          asaasApiKey?: string | null
          asaasApiUrl?: string | null
          automationRules?: Json | null
          bankAccounts?: Json | null
          captacaoOptions?: Json | null
          caseOnboardingChecklist?: Json | null
          caseStatuses?: Json | null
          caseTypes?: Json | null
          clientPositions?: Json | null
          created_at?: string
          expenseTypes?: Json | null
          googleCalendarTokens?: Json | null
          googleClientId?: string | null
          googleClientSecret?: string | null
          googleServiceAccount?: string | null
          id?: string
          lastAsaasSyncAt?: string | null
          lastSicoobImportAt?: string | null
          leadAreas?: Json | null
          leadInteractionTypes?: Json | null
          leadOrigins?: Json | null
          leadStages?: Json | null
          leadSubjects?: Json | null
          logoUrl?: string | null
          onboardingChecklist?: Json | null
          showFinanceDashboard?: boolean
          subprocessTypes?: Json | null
          taskStatuses?: Json | null
          taskTypes?: Json | null
          themeColor?: string
          transactionCategories?: Json | null
        }
        Relationships: []
      }
      suppliers: {
        Row: {
          created_at: string
          document: string | null
          email: string | null
          group_name: string | null
          id: string
          name: string
          phone: string | null
          status: string | null
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          document?: string | null
          email?: string | null
          group_name?: string | null
          id?: string
          name: string
          phone?: string | null
          status?: string | null
        }
        Update: {
          created_at?: string
          document?: string | null
          email?: string | null
          group_name?: string | null
          id?: string
          name?: string
          phone?: string | null
          status?: string | null
        }
        Relationships: []
      }
      task_audit: {
        Row: {
          action: string
          changes: NonNullable<Json>
          created_at: string
          executed_at: string
          executed_by: string | null
          executed_by_email: string | null
          executed_by_name: string | null
          id: string
          task_id: string
        }
        ComputedFields: never
        Insert: {
          action: string
          changes?: NonNullable<Json>
          created_at?: string
          executed_at?: string
          executed_by?: string | null
          executed_by_email?: string | null
          executed_by_name?: string | null
          id?: string
          task_id: string
        }
        Update: {
          action?: string
          changes?: NonNullable<Json>
          created_at?: string
          executed_at?: string
          executed_by?: string | null
          executed_by_email?: string | null
          executed_by_name?: string | null
          id?: string
          task_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "task_audit_executed_by_fkey"
            columns: ["executed_by"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "task_audit_task_id_fkey"
            columns: ["task_id"]
            isOneToOne: false
            referencedRelation: "tasks"
            referencedColumns: ["id"]
          },
        ]
      }
      task_description_entries: {
        Row: {
          content: string
          created_at: string
          created_by: string | null
          created_by_name: string | null
          id: string
          task_id: string
          updated_at: string | null
          updated_by: string | null
          updated_by_name: string | null
        }
        ComputedFields: never
        Insert: {
          content: string
          created_at?: string
          created_by?: string | null
          created_by_name?: string | null
          id?: string
          task_id: string
          updated_at?: string | null
          updated_by?: string | null
          updated_by_name?: string | null
        }
        Update: {
          content?: string
          created_at?: string
          created_by?: string | null
          created_by_name?: string | null
          id?: string
          task_id?: string
          updated_at?: string | null
          updated_by?: string | null
          updated_by_name?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "task_description_entries_created_by_fkey"
            columns: ["created_by"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "task_description_entries_task_id_fkey"
            columns: ["task_id"]
            isOneToOne: false
            referencedRelation: "tasks"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "task_description_entries_updated_by_fkey"
            columns: ["updated_by"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      tasks: {
        Row: {
          clientId: string | null
          completed_by: string | null
          created_at: string
          created_by: string | null
          description: string | null
          dueDate: string | null
          id: string
          internalNotes: string | null
          prazoLimite: string | null
          priority: string
          relatedProcessId: string | null
          responsibleId: string | null
          status: string
          title: string
          type: string
        }
        ComputedFields: never
        Insert: {
          clientId?: string | null
          completed_by?: string | null
          created_at?: string
          created_by?: string | null
          description?: string | null
          dueDate?: string | null
          id?: string
          internalNotes?: string | null
          prazoLimite?: string | null
          priority?: string
          relatedProcessId?: string | null
          responsibleId?: string | null
          status?: string
          title: string
          type?: string
        }
        Update: {
          clientId?: string | null
          completed_by?: string | null
          created_at?: string
          created_by?: string | null
          description?: string | null
          dueDate?: string | null
          id?: string
          internalNotes?: string | null
          prazoLimite?: string | null
          priority?: string
          relatedProcessId?: string | null
          responsibleId?: string | null
          status?: string
          title?: string
          type?: string
        }
        Relationships: [
          {
            foreignKeyName: "tasks_clientId_fkey"
            columns: ["clientId"]
            isOneToOne: false
            referencedRelation: "clients"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "tasks_completed_by_fkey"
            columns: ["completed_by"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "tasks_created_by_fkey"
            columns: ["created_by"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "tasks_relatedProcessId_fkey"
            columns: ["relatedProcessId"]
            isOneToOne: false
            referencedRelation: "cases"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "tasks_responsibleId_fkey"
            columns: ["responsibleId"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      transaction_cases: {
        Row: {
          case_id: string
          created_at: string
          id: string
          transaction_id: string
        }
        ComputedFields: never
        Insert: {
          case_id: string
          created_at?: string
          id?: string
          transaction_id: string
        }
        Update: {
          case_id?: string
          created_at?: string
          id?: string
          transaction_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "transaction_cases_case_id_fkey"
            columns: ["case_id"]
            isOneToOne: false
            referencedRelation: "cases"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "transaction_cases_transaction_id_fkey"
            columns: ["transaction_id"]
            isOneToOne: false
            referencedRelation: "transactions"
            referencedColumns: ["id"]
          },
        ]
      }
      transactions: {
        Row: {
          amount: number
          asaas_id: string | null
          asaas_invoice_id: string | null
          asaas_invoice_number: string | null
          asaas_invoice_status: string | null
          asaas_invoice_url: string | null
          bankAccount: string | null
          category: string
          clientId: string | null
          created_at: string
          date: string | null
          description: string
          id: string
          installment_number: number | null
          installment_total: number | null
          origem: string
          pair_id: string | null
          payment_method: string | null
          pendente_vinculo: boolean
          percentage: number | null
          plan_id: string | null
          processId: string | null
          recurring_id: string | null
          sendToFinance: boolean | null
          status: string
          supplier_group: string | null
          supplierId: string | null
          type: string
        }
        ComputedFields: never
        Insert: {
          amount?: number
          asaas_id?: string | null
          asaas_invoice_id?: string | null
          asaas_invoice_number?: string | null
          asaas_invoice_status?: string | null
          asaas_invoice_url?: string | null
          bankAccount?: string | null
          category: string
          clientId?: string | null
          created_at?: string
          date?: string | null
          description: string
          id?: string
          installment_number?: number | null
          installment_total?: number | null
          origem?: string
          pair_id?: string | null
          payment_method?: string | null
          pendente_vinculo?: boolean
          percentage?: number | null
          plan_id?: string | null
          processId?: string | null
          recurring_id?: string | null
          sendToFinance?: boolean | null
          status: string
          supplier_group?: string | null
          supplierId?: string | null
          type: string
        }
        Update: {
          amount?: number
          asaas_id?: string | null
          asaas_invoice_id?: string | null
          asaas_invoice_number?: string | null
          asaas_invoice_status?: string | null
          asaas_invoice_url?: string | null
          bankAccount?: string | null
          category?: string
          clientId?: string | null
          created_at?: string
          date?: string | null
          description?: string
          id?: string
          installment_number?: number | null
          installment_total?: number | null
          origem?: string
          pair_id?: string | null
          payment_method?: string | null
          pendente_vinculo?: boolean
          percentage?: number | null
          plan_id?: string | null
          processId?: string | null
          recurring_id?: string | null
          sendToFinance?: boolean | null
          status?: string
          supplier_group?: string | null
          supplierId?: string | null
          type?: string
        }
        Relationships: [
          {
            foreignKeyName: "transactions_clientId_fkey"
            columns: ["clientId"]
            isOneToOne: false
            referencedRelation: "clients"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "transactions_pair_id_fkey"
            columns: ["pair_id"]
            isOneToOne: false
            referencedRelation: "transactions"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "transactions_plan_id_fkey"
            columns: ["plan_id"]
            isOneToOne: false
            referencedRelation: "payment_plans"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "transactions_processId_fkey"
            columns: ["processId"]
            isOneToOne: false
            referencedRelation: "cases"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "transactions_supplierId_fkey"
            columns: ["supplierId"]
            isOneToOne: false
            referencedRelation: "suppliers"
            referencedColumns: ["id"]
          },
        ]
      }
      user_sessions: {
        Row: {
          date: string
          id: string
          last_activity_at: string
          login_at: string
          logout_at: string | null
          profile_id: string
        }
        ComputedFields: never
        Insert: {
          date?: string
          id?: string
          last_activity_at?: string
          login_at?: string
          logout_at?: string | null
          profile_id: string
        }
        Update: {
          date?: string
          id?: string
          last_activity_at?: string
          login_at?: string
          logout_at?: string | null
          profile_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "user_sessions_profile_id_fkey"
            columns: ["profile_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      whatsapp_messages: {
        Row: {
          contact_name: string
          created_at: string
          direction: string
          id: string
          message: string
          phone: string
        }
        ComputedFields: never
        Insert: {
          contact_name: string
          created_at?: string
          direction: string
          id?: string
          message: string
          phone: string
        }
        Update: {
          contact_name?: string
          created_at?: string
          direction?: string
          id?: string
          message?: string
          phone?: string
        }
        Relationships: []
      }
    }
    Views: {
      [_ in never]: never
    }
    Functions: {
      calculate_next_business_day: {
        Args: { base_date: string }
        Returns: string
      }
      can_delete_records_row: {
        Args: Record<PropertyKey, never>
        Returns: boolean
      }
      export_database_backup_json: {
        Args: Record<PropertyKey, never>
        Returns: Json
      }
      fix_pt_mojibake: { Args: { txt: string }; Returns: string }
      fn_is_admin_or_master: {
        Args: Record<PropertyKey, never>
        Returns: boolean
      }
      fn_is_master: { Args: Record<PropertyKey, never>; Returns: boolean }
      fn_task_audit_diff: { Args: { p_new: Json; p_old: Json }; Returns: Json }
    }
    Enums: {
      [_ in never]: never
    }
    CompositeTypes: {
      [_ in never]: never
    }
  }
}

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] &
        DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] &
        DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R
      }
      ? R
      : never
    : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Insert: infer I
      }
      ? I
      : never
    : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Update: infer U
      }
      ? U
      : never
    : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends (DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never) = never,
> = DefaultSchemaEnumNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends (PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never) = never,
> = PublicCompositeTypeNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never

export const Constants = {
  public: {
    Enums: {},
  },
} as const

