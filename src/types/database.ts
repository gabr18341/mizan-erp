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
    PostgrestVersion: "14.18"
  }
  public: {
    Tables: {
      branches: {
        Row: {
          address: string | null
          code: string
          company_id: string
          created_at: string
          created_by: string | null
          id: string
          is_active: boolean
          name_ar: string
          name_en: string | null
          phone: string | null
          settings: Json
          updated_at: string
          updated_by: string | null
        }
        Insert: {
          address?: string | null
          code: string
          company_id: string
          created_at?: string
          created_by?: string | null
          id?: string
          is_active?: boolean
          name_ar: string
          name_en?: string | null
          phone?: string | null
          settings?: Json
          updated_at?: string
          updated_by?: string | null
        }
        Update: {
          address?: string | null
          code?: string
          company_id?: string
          created_at?: string
          created_by?: string | null
          id?: string
          is_active?: boolean
          name_ar?: string
          name_en?: string | null
          phone?: string | null
          settings?: Json
          updated_at?: string
          updated_by?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "branches_company_id_fkey"
            columns: ["company_id"]
            isOneToOne: false
            referencedRelation: "companies"
            referencedColumns: ["id"]
          },
        ]
      }
      companies: {
        Row: {
          activity_type: string
          base_currency: string
          created_at: string
          created_by: string | null
          id: string
          logo_path: string | null
          max_branches: number
          name: string
          plan_code: string | null
          settings: Json
          status: string
          subscription_ends_at: string | null
          timezone: string
          trial_ends_at: string
          updated_at: string
          updated_by: string | null
        }
        Insert: {
          activity_type?: string
          base_currency?: string
          created_at?: string
          created_by?: string | null
          id?: string
          logo_path?: string | null
          max_branches?: number
          name: string
          plan_code?: string | null
          settings?: Json
          status?: string
          subscription_ends_at?: string | null
          timezone?: string
          trial_ends_at?: string
          updated_at?: string
          updated_by?: string | null
        }
        Update: {
          activity_type?: string
          base_currency?: string
          created_at?: string
          created_by?: string | null
          id?: string
          logo_path?: string | null
          max_branches?: number
          name?: string
          plan_code?: string | null
          settings?: Json
          status?: string
          subscription_ends_at?: string | null
          timezone?: string
          trial_ends_at?: string
          updated_at?: string
          updated_by?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "companies_plan_code_fkey"
            columns: ["plan_code"]
            isOneToOne: false
            referencedRelation: "plans"
            referencedColumns: ["code"]
          },
        ]
      }
      company_members: {
        Row: {
          all_branches: boolean
          company_id: string
          created_at: string
          created_by: string | null
          id: string
          invite_expires_at: string | null
          invite_token_hash: string | null
          invited_email: string | null
          pin_failed_count: number
          pin_hash: string | null
          pin_locked_until: string | null
          role: string
          status: string
          updated_at: string
          updated_by: string | null
          user_id: string | null
        }
        Insert: {
          all_branches?: boolean
          company_id: string
          created_at?: string
          created_by?: string | null
          id?: string
          invite_expires_at?: string | null
          invite_token_hash?: string | null
          invited_email?: string | null
          pin_failed_count?: number
          pin_hash?: string | null
          pin_locked_until?: string | null
          role: string
          status?: string
          updated_at?: string
          updated_by?: string | null
          user_id?: string | null
        }
        Update: {
          all_branches?: boolean
          company_id?: string
          created_at?: string
          created_by?: string | null
          id?: string
          invite_expires_at?: string | null
          invite_token_hash?: string | null
          invited_email?: string | null
          pin_failed_count?: number
          pin_hash?: string | null
          pin_locked_until?: string | null
          role?: string
          status?: string
          updated_at?: string
          updated_by?: string | null
          user_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "company_members_company_id_fkey"
            columns: ["company_id"]
            isOneToOne: false
            referencedRelation: "companies"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "company_members_role_fkey"
            columns: ["role"]
            isOneToOne: false
            referencedRelation: "roles"
            referencedColumns: ["code"]
          },
        ]
      }
      company_role_overrides: {
        Row: {
          company_id: string
          granted: boolean
          permission: string
          role_code: string
          updated_at: string
          updated_by: string | null
        }
        Insert: {
          company_id: string
          granted: boolean
          permission: string
          role_code: string
          updated_at?: string
          updated_by?: string | null
        }
        Update: {
          company_id?: string
          granted?: boolean
          permission?: string
          role_code?: string
          updated_at?: string
          updated_by?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "company_role_overrides_company_id_fkey"
            columns: ["company_id"]
            isOneToOne: false
            referencedRelation: "companies"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "company_role_overrides_role_code_fkey"
            columns: ["role_code"]
            isOneToOne: false
            referencedRelation: "roles"
            referencedColumns: ["code"]
          },
        ]
      }
      document_sequences: {
        Row: {
          branch_id: string
          company_id: string
          doc_type: string
          next_value: number
          prefix: string
        }
        Insert: {
          branch_id: string
          company_id: string
          doc_type: string
          next_value?: number
          prefix: string
        }
        Update: {
          branch_id?: string
          company_id?: string
          doc_type?: string
          next_value?: number
          prefix?: string
        }
        Relationships: [
          {
            foreignKeyName: "document_sequences_company_id_branch_id_fkey"
            columns: ["company_id", "branch_id"]
            isOneToOne: false
            referencedRelation: "branches"
            referencedColumns: ["company_id", "id"]
          },
          {
            foreignKeyName: "document_sequences_company_id_fkey"
            columns: ["company_id"]
            isOneToOne: false
            referencedRelation: "companies"
            referencedColumns: ["id"]
          },
        ]
      }
      member_branches: {
        Row: {
          branch_id: string
          company_id: string
          created_at: string
          member_id: string
        }
        Insert: {
          branch_id: string
          company_id: string
          created_at?: string
          member_id: string
        }
        Update: {
          branch_id?: string
          company_id?: string
          created_at?: string
          member_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "member_branches_company_id_branch_id_fkey"
            columns: ["company_id", "branch_id"]
            isOneToOne: false
            referencedRelation: "branches"
            referencedColumns: ["company_id", "id"]
          },
          {
            foreignKeyName: "member_branches_company_id_member_id_fkey"
            columns: ["company_id", "member_id"]
            isOneToOne: false
            referencedRelation: "company_members"
            referencedColumns: ["company_id", "id"]
          },
        ]
      }
      plans: {
        Row: {
          code: string
          created_at: string
          currency: string
          is_active: boolean
          max_branches: number
          name: string
          price_monthly: number
        }
        Insert: {
          code: string
          created_at?: string
          currency?: string
          is_active?: boolean
          max_branches: number
          name: string
          price_monthly?: number
        }
        Update: {
          code?: string
          created_at?: string
          currency?: string
          is_active?: boolean
          max_branches?: number
          name?: string
          price_monthly?: number
        }
        Relationships: []
      }
      platform_admins: {
        Row: {
          created_at: string
          created_by: string | null
          user_id: string
        }
        Insert: {
          created_at?: string
          created_by?: string | null
          user_id: string
        }
        Update: {
          created_at?: string
          created_by?: string | null
          user_id?: string
        }
        Relationships: []
      }
      pos_terminals: {
        Row: {
          approved_at: string | null
          approved_by: string | null
          branch_id: string
          code: string
          company_id: string
          created_at: string
          created_by: string | null
          device_fingerprint: string | null
          id: string
          last_seen_at: string | null
          last_sync_at: string | null
          name: string
          status: string
          updated_at: string
          updated_by: string | null
        }
        Insert: {
          approved_at?: string | null
          approved_by?: string | null
          branch_id: string
          code: string
          company_id: string
          created_at?: string
          created_by?: string | null
          device_fingerprint?: string | null
          id?: string
          last_seen_at?: string | null
          last_sync_at?: string | null
          name: string
          status?: string
          updated_at?: string
          updated_by?: string | null
        }
        Update: {
          approved_at?: string | null
          approved_by?: string | null
          branch_id?: string
          code?: string
          company_id?: string
          created_at?: string
          created_by?: string | null
          device_fingerprint?: string | null
          id?: string
          last_seen_at?: string | null
          last_sync_at?: string | null
          name?: string
          status?: string
          updated_at?: string
          updated_by?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "pos_terminals_company_id_branch_id_fkey"
            columns: ["company_id", "branch_id"]
            isOneToOne: false
            referencedRelation: "branches"
            referencedColumns: ["company_id", "id"]
          },
          {
            foreignKeyName: "pos_terminals_company_id_fkey"
            columns: ["company_id"]
            isOneToOne: false
            referencedRelation: "companies"
            referencedColumns: ["id"]
          },
        ]
      }
      profiles: {
        Row: {
          created_at: string
          full_name: string | null
          last_company_id: string | null
          locale: string
          phone: string | null
          updated_at: string
          user_id: string
        }
        Insert: {
          created_at?: string
          full_name?: string | null
          last_company_id?: string | null
          locale?: string
          phone?: string | null
          updated_at?: string
          user_id: string
        }
        Update: {
          created_at?: string
          full_name?: string | null
          last_company_id?: string | null
          locale?: string
          phone?: string | null
          updated_at?: string
          user_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "profiles_last_company_id_fkey"
            columns: ["last_company_id"]
            isOneToOne: false
            referencedRelation: "companies"
            referencedColumns: ["id"]
          },
        ]
      }
      role_permissions: {
        Row: {
          permission: string
          role_code: string
        }
        Insert: {
          permission: string
          role_code: string
        }
        Update: {
          permission?: string
          role_code?: string
        }
        Relationships: [
          {
            foreignKeyName: "role_permissions_role_code_fkey"
            columns: ["role_code"]
            isOneToOne: false
            referencedRelation: "roles"
            referencedColumns: ["code"]
          },
        ]
      }
      roles: {
        Row: {
          code: string
          name_ar: string
          name_en: string
        }
        Insert: {
          code: string
          name_ar: string
          name_en: string
        }
        Update: {
          code?: string
          name_ar?: string
          name_en?: string
        }
        Relationships: []
      }
      subscription_events: {
        Row: {
          amount: number | null
          company_id: string
          created_at: string
          created_by: string | null
          event: string
          id: string
          payment_note: string | null
          period_end: string | null
          period_start: string | null
          plan_code: string | null
        }
        Insert: {
          amount?: number | null
          company_id: string
          created_at?: string
          created_by?: string | null
          event: string
          id?: string
          payment_note?: string | null
          period_end?: string | null
          period_start?: string | null
          plan_code?: string | null
        }
        Update: {
          amount?: number | null
          company_id?: string
          created_at?: string
          created_by?: string | null
          event?: string
          id?: string
          payment_note?: string | null
          period_end?: string | null
          period_start?: string | null
          plan_code?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "subscription_events_company_id_fkey"
            columns: ["company_id"]
            isOneToOne: false
            referencedRelation: "companies"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "subscription_events_plan_code_fkey"
            columns: ["plan_code"]
            isOneToOne: false
            referencedRelation: "plans"
            referencedColumns: ["code"]
          },
        ]
      }
      warehouses: {
        Row: {
          branch_id: string | null
          code: string
          company_id: string
          created_at: string
          created_by: string | null
          id: string
          is_active: boolean
          is_default_sales: boolean
          kind: string
          name_ar: string
          name_en: string | null
          updated_at: string
          updated_by: string | null
        }
        Insert: {
          branch_id?: string | null
          code: string
          company_id: string
          created_at?: string
          created_by?: string | null
          id?: string
          is_active?: boolean
          is_default_sales?: boolean
          kind?: string
          name_ar: string
          name_en?: string | null
          updated_at?: string
          updated_by?: string | null
        }
        Update: {
          branch_id?: string | null
          code?: string
          company_id?: string
          created_at?: string
          created_by?: string | null
          id?: string
          is_active?: boolean
          is_default_sales?: boolean
          kind?: string
          name_ar?: string
          name_en?: string | null
          updated_at?: string
          updated_by?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "warehouses_company_id_branch_id_fkey"
            columns: ["company_id", "branch_id"]
            isOneToOne: false
            referencedRelation: "branches"
            referencedColumns: ["company_id", "id"]
          },
          {
            foreignKeyName: "warehouses_company_id_fkey"
            columns: ["company_id"]
            isOneToOne: false
            referencedRelation: "companies"
            referencedColumns: ["id"]
          },
        ]
      }
    }
    Views: {
      [_ in never]: never
    }
    Functions: {
      admin_company_list: { Args: { p_filters?: Json }; Returns: Json }
      admin_company_suspend: {
        Args: { p_company_id: string; p_reason: string }
        Returns: Json
      }
      admin_subscription_activate: {
        Args: {
          p_company_id: string
          p_months: number
          p_payment_note: string
          p_plan_code: string
        }
        Returns: Json
      }
      admin_subscription_extend: {
        Args: { p_company_id: string; p_months: number; p_payment_note: string }
        Returns: Json
      }
      approval_request: {
        Args: {
          p_approver_member_id: string
          p_company_id: string
          p_permission: string
          p_pin: string
        }
        Returns: Json
      }
      audit_log_list: {
        Args: { p_company_id: string; p_filters?: Json }
        Returns: Json
      }
      branch_upsert: {
        Args: { p_branch: Json; p_company_id: string }
        Returns: Json
      }
      company_update_settings: {
        Args: { p_company_id: string; p_settings: Json }
        Returns: Json
      }
      member_accept_invite: { Args: { p_token: string }; Returns: Json }
      member_invite: {
        Args: {
          p_branch_ids: string[]
          p_company_id: string
          p_email: string
          p_role: string
        }
        Returns: Json
      }
      member_set_pin: {
        Args: { p_company_id: string; p_pin: string }
        Returns: Json
      }
      member_suspend: {
        Args: { p_company_id: string; p_member_id: string }
        Returns: Json
      }
      member_update: {
        Args: { p_company_id: string; p_member_id: string; p_patch: Json }
        Returns: Json
      }
      onboarding_create_company: { Args: { p_payload: Json }; Returns: Json }
      role_override_set: {
        Args: {
          p_company_id: string
          p_granted: boolean
          p_permission: string
          p_role: string
        }
        Returns: Json
      }
      terminal_approve: {
        Args: { p_company_id: string; p_terminal_id: string }
        Returns: Json
      }
      terminal_register: {
        Args: {
          p_branch_id: string
          p_company_id: string
          p_fingerprint: string
          p_name: string
        }
        Returns: Json
      }
      terminal_revoke: {
        Args: { p_company_id: string; p_terminal_id: string }
        Returns: Json
      }
      warehouse_upsert: {
        Args: { p_company_id: string; p_warehouse: Json }
        Returns: Json
      }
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
