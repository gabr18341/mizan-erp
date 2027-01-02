export type Json = string | number | boolean | null | { [key: string]: Json | undefined } | Json[]
export type Database = {
  "public": {
          Tables: {
            "account_mappings": {
                  Row: {
                    "account_id": string,"branch_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"key": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "account_id": string,"branch_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"key": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "account_id"?: string,"branch_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"key"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "account_mappings_company_id_account_id_fkey"
      columns: ["company_id","account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "account_mappings_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "account_mappings_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"accounts": {
                  Row: {
                    "code": string,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"id": string,"import_basis": string | null,"import_customs": boolean,"is_active": boolean,"is_control": boolean,"is_cost_sensitive": boolean,"is_group": boolean,"name_ar": string,"name_en": string | null,"normal_balance": string,"parent_id": string | null,"system_key": string | null,"type": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "code": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"id"?: string,"import_basis"?: string | null,"import_customs"?: boolean,"is_active"?: boolean,"is_control"?: boolean,"is_cost_sensitive"?: boolean,"is_group"?: boolean,"name_ar": string,"name_en"?: string | null,"normal_balance": string,"parent_id"?: string | null,"system_key"?: string | null,"type": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "code"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"id"?: string,"import_basis"?: string | null,"import_customs"?: boolean,"is_active"?: boolean,"is_control"?: boolean,"is_cost_sensitive"?: boolean,"is_group"?: boolean,"name_ar"?: string,"name_en"?: string | null,"normal_balance"?: string,"parent_id"?: string | null,"system_key"?: string | null,"type"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "accounts_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "accounts_company_id_parent_id_fkey"
      columns: ["company_id","parent_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"advance_installments": {
                  Row: {
                    "advance_id": string,"amount": number,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"month": string,"payroll_line_id": string | null,"postpone_reason": string | null,"postponed_from": string | null,"seq": number,"status": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "advance_id": string,"amount": number,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"month": string,"payroll_line_id"?: string | null,"postpone_reason"?: string | null,"postponed_from"?: string | null,"seq": number,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "advance_id"?: string,"amount"?: number,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"month"?: string,"payroll_line_id"?: string | null,"postpone_reason"?: string | null,"postponed_from"?: string | null,"seq"?: number,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "advance_installments_company_id_advance_id_fkey"
      columns: ["company_id","advance_id"]
isOneToOne: false
      referencedRelation: "employee_advances"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "advance_installments_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "advance_installments_company_id_postponed_from_fkey"
      columns: ["company_id","postponed_from"]
isOneToOne: false
      referencedRelation: "advance_installments"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"attendance_days": {
                  Row: {
                    "branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"day": string,"employee_id": string,"id": string,"late_minutes": number,"leave_type_id": string | null,"note": string | null,"overtime_hours": number,"recorded_by": string | null,"source": string,"status": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"day": string,"employee_id": string,"id"?: string,"late_minutes"?: number,"leave_type_id"?: string | null,"note"?: string | null,"overtime_hours"?: number,"recorded_by"?: string | null,"source"?: string,"status": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"day"?: string,"employee_id"?: string,"id"?: string,"late_minutes"?: number,"leave_type_id"?: string | null,"note"?: string | null,"overtime_hours"?: number,"recorded_by"?: string | null,"source"?: string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "attendance_days_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "attendance_days_company_id_employee_id_fkey"
      columns: ["company_id","employee_id"]
isOneToOne: false
      referencedRelation: "employees"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "attendance_days_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "attendance_days_company_id_leave_type_id_fkey"
      columns: ["company_id","leave_type_id"]
isOneToOne: false
      referencedRelation: "leave_types"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"batches": {
                  Row: {
                    "batch_no": string,"company_id": string,"created_at": string,"created_by": string | null,"expiry_date": string | null,"id": string,"item_id": string,"production_date": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "batch_no": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"expiry_date"?: string | null,"id"?: string,"item_id": string,"production_date"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "batch_no"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"expiry_date"?: string | null,"id"?: string,"item_id"?: string,"production_date"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "batches_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "batches_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"branch_item_prices": {
                  Row: {
                    "branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"item_unit_id": string,"price": number,"price_list_id": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_unit_id": string,"price": number,"price_list_id": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_unit_id"?: string,"price"?: number,"price_list_id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "branch_item_prices_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "branch_item_prices_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "branch_item_prices_company_id_item_unit_id_fkey"
      columns: ["company_id","item_unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "branch_item_prices_company_id_price_list_id_fkey"
      columns: ["company_id","price_list_id"]
isOneToOne: false
      referencedRelation: "price_lists"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"branches": {
                  Row: {
                    "address": string | null,"city": string | null,"code": string,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"is_active": boolean,"name_ar": string,"name_en": string | null,"phone": string | null,"settings": NonNullable<Json>,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "address"?: string | null,"city"?: string | null,"code": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar": string,"name_en"?: string | null,"phone"?: string | null,"settings"?: NonNullable<Json>,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "address"?: string | null,"city"?: string | null,"code"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar"?: string,"name_en"?: string | null,"phone"?: string | null,"settings"?: NonNullable<Json>,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "branches_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"cash_accounts": {
                  Row: {
                    "account_id": string,"branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"id": string,"is_active": boolean,"kind": string,"name": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "account_id": string,"branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"id"?: string,"is_active"?: boolean,"kind": string,"name": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "account_id"?: string,"branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"id"?: string,"is_active"?: boolean,"kind"?: string,"name"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "cash_accounts_company_id_account_id_fkey"
      columns: ["company_id","account_id"]
isOneToOne: true
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "cash_accounts_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "cash_accounts_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"companies": {
                  Row: {
                    "activity_type": string,"address": string | null,"base_currency": string,"city": string | null,"commercial_registration": string | null,"country": string | null,"created_at": string,"created_by": string | null,"email": string | null,"id": string,"legal_name": string | null,"logo_path": string | null,"max_branches": number,"max_terminals": number | null,"max_users": number | null,"name": string,"name_en": string | null,"phone": string | null,"plan_code": string | null,"settings": NonNullable<Json>,"status": string,"subscription_ends_at": string | null,"tax_number": string | null,"timezone": string,"trial_ends_at": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "activity_type"?: string,"address"?: string | null,"base_currency"?: string,"city"?: string | null,"commercial_registration"?: string | null,"country"?: string | null,"created_at"?: string,"created_by"?: string | null,"email"?: string | null,"id"?: string,"legal_name"?: string | null,"logo_path"?: string | null,"max_branches"?: number,"max_terminals"?: number | null,"max_users"?: number | null,"name": string,"name_en"?: string | null,"phone"?: string | null,"plan_code"?: string | null,"settings"?: NonNullable<Json>,"status"?: string,"subscription_ends_at"?: string | null,"tax_number"?: string | null,"timezone"?: string,"trial_ends_at"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "activity_type"?: string,"address"?: string | null,"base_currency"?: string,"city"?: string | null,"commercial_registration"?: string | null,"country"?: string | null,"created_at"?: string,"created_by"?: string | null,"email"?: string | null,"id"?: string,"legal_name"?: string | null,"logo_path"?: string | null,"max_branches"?: number,"max_terminals"?: number | null,"max_users"?: number | null,"name"?: string,"name_en"?: string | null,"phone"?: string | null,"plan_code"?: string | null,"settings"?: NonNullable<Json>,"status"?: string,"subscription_ends_at"?: string | null,"tax_number"?: string | null,"timezone"?: string,"trial_ends_at"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "companies_plan_code_fkey"
      columns: ["plan_code"]
isOneToOne: false
      referencedRelation: "plans"
      referencedColumns: ["code"]
    }
                  ]
                },"company_credit_movements": {
                  Row: {
                    "amount": number,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"id": string,"reason": string,"request_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"id"?: string,"reason": string,"request_id": string
                  }
                  Update: {
                    "amount"?: number,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"id"?: string,"reason"?: string,"request_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "company_credit_movements_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "company_credit_movements_request_id_fkey"
      columns: ["request_id"]
isOneToOne: false
      referencedRelation: "subscription_requests"
      referencedColumns: ["id"]
    }
                  ]
                },"company_members": {
                  Row: {
                    "accepted_at": string | null,"all_branches": boolean,"company_id": string,"created_at": string,"created_by": string | null,"first_seen_at": string | null,"id": string,"invite_code_at": string | null,"invite_email_at": string | null,"invite_email_status": string,"invite_expires_at": string | null,"invite_opened_at": string | null,"invite_proved_at": string | null,"invite_token_hash": string | null,"invited_email": string | null,"pin_failed_count": number,"pin_hash": string | null,"pin_locked_until": string | null,"pos_pin_failed_count": number,"pos_pin_hash": string | null,"pos_pin_locked_until": string | null,"role": string,"status": string,"updated_at": string,"updated_by": string | null,"user_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "accepted_at"?: string | null,"all_branches"?: boolean,"company_id": string,"created_at"?: string,"created_by"?: string | null,"first_seen_at"?: string | null,"id"?: string,"invite_code_at"?: string | null,"invite_email_at"?: string | null,"invite_email_status"?: string,"invite_expires_at"?: string | null,"invite_opened_at"?: string | null,"invite_proved_at"?: string | null,"invite_token_hash"?: string | null,"invited_email"?: string | null,"pin_failed_count"?: number,"pin_hash"?: string | null,"pin_locked_until"?: string | null,"pos_pin_failed_count"?: number,"pos_pin_hash"?: string | null,"pos_pin_locked_until"?: string | null,"role": string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"user_id"?: string | null
                  }
                  Update: {
                    "accepted_at"?: string | null,"all_branches"?: boolean,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"first_seen_at"?: string | null,"id"?: string,"invite_code_at"?: string | null,"invite_email_at"?: string | null,"invite_email_status"?: string,"invite_expires_at"?: string | null,"invite_opened_at"?: string | null,"invite_proved_at"?: string | null,"invite_token_hash"?: string | null,"invited_email"?: string | null,"pin_failed_count"?: number,"pin_hash"?: string | null,"pin_locked_until"?: string | null,"pos_pin_failed_count"?: number,"pos_pin_hash"?: string | null,"pos_pin_locked_until"?: string | null,"role"?: string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"user_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "company_members_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "company_members_role_fkey"
      columns: ["role"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["code"]
    }
                  ]
                },"company_role_overrides": {
                  Row: {
                    "company_id": string,"granted": boolean,"permission": string,"role_code": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"granted": boolean,"permission": string,"role_code": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"granted"?: boolean,"permission"?: string,"role_code"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "company_role_overrides_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "company_role_overrides_role_code_fkey"
      columns: ["role_code"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["code"]
    }
                  ]
                },"customer_branches": {
                  Row: {
                    "branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"customer_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"customer_id": string
                  }
                  Update: {
                    "branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"customer_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "customer_branches_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "customer_branches_company_id_customer_id_fkey"
      columns: ["company_id","customer_id"]
isOneToOne: false
      referencedRelation: "customers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"customer_opening_lines": {
                  Row: {
                    "amount": number,"company_id": string,"due_date": string | null,"line_no": number,"opening_id": string,"reference": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"company_id": string,"due_date"?: string | null,"line_no": number,"opening_id": string,"reference"?: string | null
                  }
                  Update: {
                    "amount"?: number,"company_id"?: string,"due_date"?: string | null,"line_no"?: number,"opening_id"?: string,"reference"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "customer_opening_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "customer_opening_lines_company_id_opening_id_fkey"
      columns: ["company_id","opening_id"]
isOneToOne: false
      referencedRelation: "customer_openings"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"customer_openings": {
                  Row: {
                    "amount": number,"amount_base": number,"branch_id": string,"client_request_id": string,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"customer_id": string,"entry_date": string,"exchange_rate": number,"id": string,"journal_entry_id": string,"line_count": number,"request_hash": string,"status": string,"undo_entry_id": string | null,"undone_at": string | null,"undone_by": string | null,"undone_reason": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"amount_base": number,"branch_id": string,"client_request_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"customer_id": string,"entry_date": string,"exchange_rate": number,"id"?: string,"journal_entry_id": string,"line_count": number,"request_hash": string,"status"?: string,"undo_entry_id"?: string | null,"undone_at"?: string | null,"undone_by"?: string | null,"undone_reason"?: string | null
                  }
                  Update: {
                    "amount"?: number,"amount_base"?: number,"branch_id"?: string,"client_request_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"customer_id"?: string,"entry_date"?: string,"exchange_rate"?: number,"id"?: string,"journal_entry_id"?: string,"line_count"?: number,"request_hash"?: string,"status"?: string,"undo_entry_id"?: string | null,"undone_at"?: string | null,"undone_by"?: string | null,"undone_reason"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "customer_openings_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "customer_openings_company_id_customer_id_fkey"
      columns: ["company_id","customer_id"]
isOneToOne: false
      referencedRelation: "customers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "customer_openings_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "customer_openings_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "customer_openings_company_id_undo_entry_id_fkey"
      columns: ["company_id","undo_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"customers": {
                  Row: {
                    "address": string | null,"all_branches": boolean,"category_id": string | null,"city": string | null,"code": string,"commercial_registration": string | null,"company_id": string,"contact_name": string | null,"created_at": string,"created_by": string | null,"credit_limit": number | null,"currency": string,"customer_type": string,"email": string | null,"id": string,"is_active": boolean,"is_cash_customer": boolean,"name": string,"name_en": string | null,"national_id": string | null,"notes": string | null,"passport_no": string | null,"payment_terms_days": number | null,"phone": string | null,"phone2": string | null,"price_list_id": string | null,"tax_number": string | null,"updated_at": string,"updated_by": string | null,"whatsapp": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "address"?: string | null,"all_branches"?: boolean,"category_id"?: string | null,"city"?: string | null,"code": string,"commercial_registration"?: string | null,"company_id": string,"contact_name"?: string | null,"created_at"?: string,"created_by"?: string | null,"credit_limit"?: number | null,"currency"?: string,"customer_type"?: string,"email"?: string | null,"id"?: string,"is_active"?: boolean,"is_cash_customer"?: boolean,"name": string,"name_en"?: string | null,"national_id"?: string | null,"notes"?: string | null,"passport_no"?: string | null,"payment_terms_days"?: number | null,"phone"?: string | null,"phone2"?: string | null,"price_list_id"?: string | null,"tax_number"?: string | null,"updated_at"?: string,"updated_by"?: string | null,"whatsapp"?: string | null
                  }
                  Update: {
                    "address"?: string | null,"all_branches"?: boolean,"category_id"?: string | null,"city"?: string | null,"code"?: string,"commercial_registration"?: string | null,"company_id"?: string,"contact_name"?: string | null,"created_at"?: string,"created_by"?: string | null,"credit_limit"?: number | null,"currency"?: string,"customer_type"?: string,"email"?: string | null,"id"?: string,"is_active"?: boolean,"is_cash_customer"?: boolean,"name"?: string,"name_en"?: string | null,"national_id"?: string | null,"notes"?: string | null,"passport_no"?: string | null,"payment_terms_days"?: number | null,"phone"?: string | null,"phone2"?: string | null,"price_list_id"?: string | null,"tax_number"?: string | null,"updated_at"?: string,"updated_by"?: string | null,"whatsapp"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "customers_category_fk"
      columns: ["company_id","category_id"]
isOneToOne: false
      referencedRelation: "party_categories"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "customers_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "customers_company_id_price_list_id_fkey"
      columns: ["company_id","price_list_id"]
isOneToOne: false
      referencedRelation: "price_lists"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"delivery_note_lines": {
                  Row: {
                    "base_qty": number,"batch_id": string | null,"company_id": string,"factor": number,"id": string,"invoice_line_id": string,"item_id": string,"line_no": number,"note_id": string,"remaining_base": number,"stock_move_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"batch_id"?: string | null,"company_id": string,"factor": number,"id"?: string,"invoice_line_id": string,"item_id": string,"line_no": number,"note_id": string,"remaining_base": number,"stock_move_id"?: string | null
                  }
                  Update: {
                    "base_qty"?: number,"batch_id"?: string | null,"company_id"?: string,"factor"?: number,"id"?: string,"invoice_line_id"?: string,"item_id"?: string,"line_no"?: number,"note_id"?: string,"remaining_base"?: number,"stock_move_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "delivery_note_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "delivery_note_lines_company_id_invoice_line_id_fkey"
      columns: ["company_id","invoice_line_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "delivery_note_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "delivery_note_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "delivery_note_lines_company_id_note_id_fkey"
      columns: ["company_id","note_id"]
isOneToOne: false
      referencedRelation: "delivery_notes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "delivery_note_lines_company_id_stock_move_id_fkey"
      columns: ["company_id","stock_move_id"]
isOneToOne: false
      referencedRelation: "stock_moves"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "delivery_note_lines_company_id_stock_move_id_fkey"
      columns: ["company_id","stock_move_id"]
isOneToOne: false
      referencedRelation: "v_stock_moves_costed"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"delivery_notes": {
                  Row: {
                    "branch_id": string,"client_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"customer_id": string,"id": string,"invoice_id": string,"journal_entry_id": string | null,"kind": string,"note_date": string,"notes": string | null,"number": string,"receiver_name": string | null,"request_hash": string | null,"reversal_entry_id": string | null,"reverse_date": string | null,"reverse_reason": string | null,"reverse_request_id": string | null,"reversed_at": string | null,"reversed_by": string | null,"status": string,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"client_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"customer_id": string,"id"?: string,"invoice_id": string,"journal_entry_id"?: string | null,"kind": string,"note_date": string,"notes"?: string | null,"number": string,"receiver_name"?: string | null,"request_hash"?: string | null,"reversal_entry_id"?: string | null,"reverse_date"?: string | null,"reverse_reason"?: string | null,"reverse_request_id"?: string | null,"reversed_at"?: string | null,"reversed_by"?: string | null,"status"?: string,"warehouse_id": string
                  }
                  Update: {
                    "branch_id"?: string,"client_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"customer_id"?: string,"id"?: string,"invoice_id"?: string,"journal_entry_id"?: string | null,"kind"?: string,"note_date"?: string,"notes"?: string | null,"number"?: string,"receiver_name"?: string | null,"request_hash"?: string | null,"reversal_entry_id"?: string | null,"reverse_date"?: string | null,"reverse_reason"?: string | null,"reverse_request_id"?: string | null,"reversed_at"?: string | null,"reversed_by"?: string | null,"status"?: string,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "delivery_notes_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "delivery_notes_company_id_customer_id_fkey"
      columns: ["company_id","customer_id"]
isOneToOne: false
      referencedRelation: "customers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "delivery_notes_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "delivery_notes_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_open"
      referencedColumns: ["company_id","invoice_id"]
    },{
      foreignKeyName: "delivery_notes_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "delivery_notes_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "delivery_notes_company_id_reversal_entry_id_fkey"
      columns: ["company_id","reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "delivery_notes_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"departments": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"id": string,"is_active": boolean,"name_ar": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "departments_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"document_attachments": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string,"document_id": string,"document_type": string,"file_name": string,"id": string,"mime_type": string,"path": string,"removed_at": string | null,"removed_by": string | null,"size_bytes": number
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by": string,"document_id": string,"document_type": string,"file_name": string,"id"?: string,"mime_type": string,"path": string,"removed_at"?: string | null,"removed_by"?: string | null,"size_bytes": number
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string,"document_id"?: string,"document_type"?: string,"file_name"?: string,"id"?: string,"mime_type"?: string,"path"?: string,"removed_at"?: string | null,"removed_by"?: string | null,"size_bytes"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "document_attachments_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"document_payments": {
                  Row: {
                    "amount": number,"amount_base": number,"attachment_path": string | null,"branch_id": string,"cash_account_id": string | null,"change_amount": number,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"document_id": string,"document_type": string,"id": string,"line_no": number,"method": string,"rate": number,"reference": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"amount_base": number,"attachment_path"?: string | null,"branch_id": string,"cash_account_id"?: string | null,"change_amount"?: number,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"document_id": string,"document_type": string,"id"?: string,"line_no": number,"method": string,"rate": number,"reference"?: string | null
                  }
                  Update: {
                    "amount"?: number,"amount_base"?: number,"attachment_path"?: string | null,"branch_id"?: string,"cash_account_id"?: string | null,"change_amount"?: number,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"document_id"?: string,"document_type"?: string,"id"?: string,"line_no"?: number,"method"?: string,"rate"?: number,"reference"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "document_payments_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "document_payments_company_id_cash_account_id_fkey"
      columns: ["company_id","cash_account_id"]
isOneToOne: false
      referencedRelation: "cash_accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "document_payments_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"document_sequences": {
                  Row: {
                    "branch_id": string,"company_id": string,"doc_type": string,"next_value": number,"prefix": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"company_id": string,"doc_type": string,"next_value"?: number,"prefix": string
                  }
                  Update: {
                    "branch_id"?: string,"company_id"?: string,"doc_type"?: string,"next_value"?: number,"prefix"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "document_sequences_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "document_sequences_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"employee_advances": {
                  Row: {
                    "advance_date": string,"amount": number,"branch_id": string,"cancelled_at": string | null,"company_id": string,"created_at": string,"created_by": string | null,"employee_id": string,"entry_id": string | null,"id": string,"installment_amount": number,"installments": number,"notes": string | null,"number": string,"payroll_line_id": string | null,"request_hash": string,"request_id": string,"start_month": string,"status": string,"updated_at": string,"updated_by": string | null,"voucher_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "advance_date": string,"amount": number,"branch_id": string,"cancelled_at"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"employee_id": string,"entry_id"?: string | null,"id"?: string,"installment_amount": number,"installments": number,"notes"?: string | null,"number": string,"payroll_line_id"?: string | null,"request_hash": string,"request_id": string,"start_month": string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"voucher_id"?: string | null
                  }
                  Update: {
                    "advance_date"?: string,"amount"?: number,"branch_id"?: string,"cancelled_at"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"employee_id"?: string,"entry_id"?: string | null,"id"?: string,"installment_amount"?: number,"installments"?: number,"notes"?: string | null,"number"?: string,"payroll_line_id"?: string | null,"request_hash"?: string,"request_id"?: string,"start_month"?: string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"voucher_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "employee_advances_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employee_advances_company_id_employee_id_fkey"
      columns: ["company_id","employee_id"]
isOneToOne: false
      referencedRelation: "employees"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employee_advances_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "employee_advances_company_id_voucher_id_fkey"
      columns: ["company_id","voucher_id"]
isOneToOne: true
      referencedRelation: "vouchers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employee_advances_entry_fkey"
      columns: ["company_id","entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employee_advances_payroll_line_fkey"
      columns: ["company_id","payroll_line_id"]
isOneToOne: false
      referencedRelation: "payroll_lines"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"employee_components": {
                  Row: {
                    "company_id": string,"component_id": string,"created_at": string,"created_by": string | null,"effective_from": string,"effective_to": string | null,"employee_id": string,"id": string,"rate": number | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"component_id": string,"created_at"?: string,"created_by"?: string | null,"effective_from": string,"effective_to"?: string | null,"employee_id": string,"id"?: string,"rate"?: number | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"component_id"?: string,"created_at"?: string,"created_by"?: string | null,"effective_from"?: string,"effective_to"?: string | null,"employee_id"?: string,"id"?: string,"rate"?: number | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "employee_components_company_id_component_id_fkey"
      columns: ["company_id","component_id"]
isOneToOne: false
      referencedRelation: "pay_components"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employee_components_company_id_employee_id_fkey"
      columns: ["company_id","employee_id"]
isOneToOne: false
      referencedRelation: "employees"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employee_components_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"employee_contact": {
                  Row: {
                    "address": string | null,"company_id": string,"created_at": string,"created_by": string | null,"email": string | null,"emergency_name": string | null,"emergency_phone": string | null,"emergency_relation": string | null,"employee_id": string,"id": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "address"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"email"?: string | null,"emergency_name"?: string | null,"emergency_phone"?: string | null,"emergency_relation"?: string | null,"employee_id": string,"id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "address"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"email"?: string | null,"emergency_name"?: string | null,"emergency_phone"?: string | null,"emergency_relation"?: string | null,"employee_id"?: string,"id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "employee_contact_company_id_employee_id_fkey"
      columns: ["company_id","employee_id"]
isOneToOne: true
      referencedRelation: "employees"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employee_contact_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"employee_identity": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"date_of_birth": string | null,"employee_id": string,"gender": string | null,"id": string,"id_expiry": string | null,"id_number": string | null,"id_type": string | null,"nationality": string | null,"social_insurance_no": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"date_of_birth"?: string | null,"employee_id": string,"gender"?: string | null,"id"?: string,"id_expiry"?: string | null,"id_number"?: string | null,"id_type"?: string | null,"nationality"?: string | null,"social_insurance_no"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"date_of_birth"?: string | null,"employee_id"?: string,"gender"?: string | null,"id"?: string,"id_expiry"?: string | null,"id_number"?: string | null,"id_type"?: string | null,"nationality"?: string | null,"social_insurance_no"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "employee_identity_company_id_employee_id_fkey"
      columns: ["company_id","employee_id"]
isOneToOne: true
      referencedRelation: "employees"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employee_identity_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"employee_salary": {
                  Row: {
                    "basic": number,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"effective_from": string,"employee_id": string,"id": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "basic": number,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"effective_from": string,"employee_id": string,"id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "basic"?: number,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"effective_from"?: string,"employee_id"?: string,"id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "employee_salary_company_id_employee_id_fkey"
      columns: ["company_id","employee_id"]
isOneToOne: false
      referencedRelation: "employees"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employee_salary_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"employees": {
                  Row: {
                    "bank_account_display": string | null,"branch_id": string,"code": string,"company_id": string,"created_at": string,"created_by": string | null,"department_id": string | null,"ended_on": string | null,"full_name": string,"hired_on": string,"id": string,"job_title": string | null,"member_id": string | null,"notes": string | null,"pay_method": string,"phone": string | null,"status": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "bank_account_display"?: string | null,"branch_id": string,"code": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"department_id"?: string | null,"ended_on"?: string | null,"full_name": string,"hired_on": string,"id"?: string,"job_title"?: string | null,"member_id"?: string | null,"notes"?: string | null,"pay_method"?: string,"phone"?: string | null,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "bank_account_display"?: string | null,"branch_id"?: string,"code"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"department_id"?: string | null,"ended_on"?: string | null,"full_name"?: string,"hired_on"?: string,"id"?: string,"job_title"?: string | null,"member_id"?: string | null,"notes"?: string | null,"pay_method"?: string,"phone"?: string | null,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "employees_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employees_company_id_department_id_fkey"
      columns: ["company_id","department_id"]
isOneToOne: false
      referencedRelation: "departments"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "employees_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "employees_company_id_member_id_fkey"
      columns: ["company_id","member_id"]
isOneToOne: true
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"exchange_rates": {
                  Row: {
                    "company_id": string,"created_at": string,"currency": string,"effective_at": string,"entered_by": string | null,"id": string,"rate": number
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"currency": string,"effective_at"?: string,"entered_by"?: string | null,"id"?: string,"rate": number
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"currency"?: string,"effective_at"?: string,"entered_by"?: string | null,"id"?: string,"rate"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "exchange_rates_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"fiscal_periods": {
                  Row: {
                    "closed_at": string | null,"closed_by": string | null,"company_id": string,"created_at": string,"created_by": string | null,"end_date": string,"fiscal_year_id": string,"id": string,"start_date": string,"status": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "closed_at"?: string | null,"closed_by"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"end_date": string,"fiscal_year_id": string,"id"?: string,"start_date": string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "closed_at"?: string | null,"closed_by"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"end_date"?: string,"fiscal_year_id"?: string,"id"?: string,"start_date"?: string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "fiscal_periods_company_id_fiscal_year_id_fkey"
      columns: ["company_id","fiscal_year_id"]
isOneToOne: false
      referencedRelation: "fiscal_years"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "fiscal_periods_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"fiscal_years": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"end_date": string,"id": string,"start_date": string,"status": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"end_date": string,"id"?: string,"start_date": string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"end_date"?: string,"id"?: string,"start_date"?: string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "fiscal_years_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"hr_settings": {
                  Row: {
                    "absence_divisor": number,"company_id": string,"created_at": string,"created_by": string | null,"default_present": boolean,"late_rule": NonNullable<Json>,"overtime_rate": number,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "absence_divisor"?: number,"company_id": string,"created_at"?: string,"created_by"?: string | null,"default_present"?: boolean,"late_rule"?: NonNullable<Json>,"overtime_rate"?: number,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "absence_divisor"?: number,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"default_present"?: boolean,"late_rule"?: NonNullable<Json>,"overtime_rate"?: number,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "hr_settings_company_id_fkey"
      columns: ["company_id"]
isOneToOne: true
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"import_jobs": {
                  Row: {
                    "client_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"errors": NonNullable<Json>,"file_name": string | null,"id": string,"kind": string,"result": NonNullable<Json>,"row_count": number,"rows_hash": string,"status": string
                  }
                  ComputedFields: never
                  Insert: {
                    "client_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"errors"?: NonNullable<Json>,"file_name"?: string | null,"id"?: string,"kind": string,"result"?: NonNullable<Json>,"row_count": number,"rows_hash": string,"status"?: string
                  }
                  Update: {
                    "client_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"errors"?: NonNullable<Json>,"file_name"?: string | null,"id"?: string,"kind"?: string,"result"?: NonNullable<Json>,"row_count"?: number,"rows_hash"?: string,"status"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "import_jobs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"item_barcodes": {
                  Row: {
                    "barcode": string,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"item_id": string,"item_unit_id": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "barcode": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_id": string,"item_unit_id": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "barcode"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_id"?: string,"item_unit_id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "item_barcodes_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "item_barcodes_company_id_item_id_item_unit_id_fkey"
      columns: ["company_id","item_id","item_unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","id"]
    }
                  ]
                },"item_categories": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"id": string,"is_active": boolean,"name_ar": string,"name_en": string | null,"parent_id": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar": string,"name_en"?: string | null,"parent_id"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar"?: string,"name_en"?: string | null,"parent_id"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "item_categories_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "item_categories_company_id_parent_id_fkey"
      columns: ["company_id","parent_id"]
isOneToOne: false
      referencedRelation: "item_categories"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"item_costs": {
                  Row: {
                    "avg_cost_base": number,"company_id": string,"item_id": string,"last_cost_base": number | null,"stock_value_base": number,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "avg_cost_base"?: number,"company_id": string,"item_id": string,"last_cost_base"?: number | null,"stock_value_base"?: number,"updated_at"?: string
                  }
                  Update: {
                    "avg_cost_base"?: number,"company_id"?: string,"item_id"?: string,"last_cost_base"?: number | null,"stock_value_base"?: number,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "item_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "item_costs_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"item_prices": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"id": string,"item_id": string,"item_unit_id": string,"price": number,"price_list_id": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_id": string,"item_unit_id": string,"price": number,"price_list_id": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_id"?: string,"item_unit_id"?: string,"price"?: number,"price_list_id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "item_prices_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "item_prices_company_id_item_id_item_unit_id_fkey"
      columns: ["company_id","item_id","item_unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "item_prices_company_id_price_list_id_fkey"
      columns: ["company_id","price_list_id"]
isOneToOne: false
      referencedRelation: "price_lists"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"item_units": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"factor": number,"id": string,"item_id": string,"unit_id": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"factor": number,"id"?: string,"item_id": string,"unit_id": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"factor"?: number,"id"?: string,"item_id"?: string,"unit_id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "item_units_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "item_units_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "item_units_company_id_unit_id_fkey"
      columns: ["company_id","unit_id"]
isOneToOne: false
      referencedRelation: "units"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"item_value_shifts": {
                  Row: {
                    "avg_after": number | null,"avg_before": number | null,"branch_id": string,"cogs_amount": number,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"inventory_amount": number,"item_id": string,"kept_qty": number,"own_transit_qty": number,"pool_qty": number,"received_amount": number,"received_qty": number,"shift_date": string,"source_id": string,"source_type": string,"undo": boolean
                  }
                  ComputedFields: never
                  Insert: {
                    "avg_after"?: number | null,"avg_before"?: number | null,"branch_id": string,"cogs_amount": number,"company_id": string,"created_at": string,"created_by"?: string | null,"id"?: string,"inventory_amount": number,"item_id": string,"kept_qty": number,"own_transit_qty": number,"pool_qty": number,"received_amount": number,"received_qty": number,"shift_date": string,"source_id": string,"source_type": string,"undo"?: boolean
                  }
                  Update: {
                    "avg_after"?: number | null,"avg_before"?: number | null,"branch_id"?: string,"cogs_amount"?: number,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"inventory_amount"?: number,"item_id"?: string,"kept_qty"?: number,"own_transit_qty"?: number,"pool_qty"?: number,"received_amount"?: number,"received_qty"?: number,"shift_date"?: string,"source_id"?: string,"source_type"?: string,"undo"?: boolean
                  }
                  Relationships: [
                    {
      foreignKeyName: "item_value_shifts_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "item_value_shifts_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "item_value_shifts_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"item_warehouse_settings": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"item_id": string,"min_stock": number,"updated_at": string,"updated_by": string | null,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"item_id": string,"min_stock": number,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id": string
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"item_id"?: string,"min_stock"?: number,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "item_warehouse_settings_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "item_warehouse_settings_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "item_warehouse_settings_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"items": {
                  Row: {
                    "base_unit_id": string,"brand": string | null,"category_id": string | null,"code": string,"company_id": string,"created_at": string,"created_by": string | null,"description": string | null,"expiry_alert_days": number,"hs_code": string | null,"id": string,"image_path": string | null,"is_active": boolean,"is_purchasable": boolean,"is_sellable": boolean,"is_weighed": boolean,"kind": string,"min_sale_price": number | null,"min_stock": number | null,"name_ar": string,"name_en": string | null,"preferred_supplier_id": string | null,"price_currency": string,"purchase_unit_id": string | null,"reorder_qty": number | null,"sale_unit_id": string | null,"scale_code": string | null,"tax_id": string | null,"thumb_path": string | null,"track_batches": boolean,"updated_at": string,"updated_by": string | null,"volume_m3": number | null,"weight_kg": number | null
                  }
                  ComputedFields: never
                  Insert: {
                    "base_unit_id": string,"brand"?: string | null,"category_id"?: string | null,"code": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"description"?: string | null,"expiry_alert_days"?: number,"hs_code"?: string | null,"id"?: string,"image_path"?: string | null,"is_active"?: boolean,"is_purchasable"?: boolean,"is_sellable"?: boolean,"is_weighed"?: boolean,"kind"?: string,"min_sale_price"?: number | null,"min_stock"?: number | null,"name_ar": string,"name_en"?: string | null,"preferred_supplier_id"?: string | null,"price_currency"?: string,"purchase_unit_id"?: string | null,"reorder_qty"?: number | null,"sale_unit_id"?: string | null,"scale_code"?: string | null,"tax_id"?: string | null,"thumb_path"?: string | null,"track_batches"?: boolean,"updated_at"?: string,"updated_by"?: string | null,"volume_m3"?: number | null,"weight_kg"?: number | null
                  }
                  Update: {
                    "base_unit_id"?: string,"brand"?: string | null,"category_id"?: string | null,"code"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"description"?: string | null,"expiry_alert_days"?: number,"hs_code"?: string | null,"id"?: string,"image_path"?: string | null,"is_active"?: boolean,"is_purchasable"?: boolean,"is_sellable"?: boolean,"is_weighed"?: boolean,"kind"?: string,"min_sale_price"?: number | null,"min_stock"?: number | null,"name_ar"?: string,"name_en"?: string | null,"preferred_supplier_id"?: string | null,"price_currency"?: string,"purchase_unit_id"?: string | null,"reorder_qty"?: number | null,"sale_unit_id"?: string | null,"scale_code"?: string | null,"tax_id"?: string | null,"thumb_path"?: string | null,"track_batches"?: boolean,"updated_at"?: string,"updated_by"?: string | null,"volume_m3"?: number | null,"weight_kg"?: number | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "items_company_id_base_unit_id_fkey"
      columns: ["company_id","base_unit_id"]
isOneToOne: false
      referencedRelation: "units"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "items_company_id_category_id_fkey"
      columns: ["company_id","category_id"]
isOneToOne: false
      referencedRelation: "item_categories"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "items_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "items_company_id_tax_id_fkey"
      columns: ["company_id","tax_id"]
isOneToOne: false
      referencedRelation: "taxes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "items_preferred_supplier_fk"
      columns: ["company_id","preferred_supplier_id"]
isOneToOne: false
      referencedRelation: "suppliers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "items_purchase_unit_fk"
      columns: ["company_id","id","purchase_unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","unit_id"]
    },{
      foreignKeyName: "items_sale_unit_fk"
      columns: ["company_id","id","sale_unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","unit_id"]
    }
                  ]
                },"journal_entries": {
                  Row: {
                    "branch_id": string,"client_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"description": string | null,"draft_lines": Json | null,"entry_date": string,"id": string,"number": string | null,"posted_at": string | null,"posted_by": string | null,"reversal_of": string | null,"source_id": string,"source_type": string,"status": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"client_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"description"?: string | null,"draft_lines"?: Json | null,"entry_date": string,"id"?: string,"number"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"reversal_of"?: string | null,"source_id": string,"source_type": string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "branch_id"?: string,"client_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"description"?: string | null,"draft_lines"?: Json | null,"entry_date"?: string,"id"?: string,"number"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"reversal_of"?: string | null,"source_id"?: string,"source_type"?: string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "journal_entries_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "journal_entries_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "journal_entries_company_id_reversal_of_fkey"
      columns: ["company_id","reversal_of"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"journal_lines": {
                  Row: {
                    "account_id": string,"amount_currency": number,"branch_id": string,"company_id": string,"counterparty_branch_id": string | null,"created_at": string,"credit": number,"currency": string,"debit": number,"entry_date": string,"entry_id": string,"exchange_rate": number,"id": string,"line_no": number,"memo": string | null,"party_id": string | null,"party_type": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "account_id": string,"amount_currency": number,"branch_id": string,"company_id": string,"counterparty_branch_id"?: string | null,"created_at"?: string,"credit"?: number,"currency": string,"debit"?: number,"entry_date": string,"entry_id": string,"exchange_rate": number,"id"?: string,"line_no": number,"memo"?: string | null,"party_id"?: string | null,"party_type"?: string | null
                  }
                  Update: {
                    "account_id"?: string,"amount_currency"?: number,"branch_id"?: string,"company_id"?: string,"counterparty_branch_id"?: string | null,"created_at"?: string,"credit"?: number,"currency"?: string,"debit"?: number,"entry_date"?: string,"entry_id"?: string,"exchange_rate"?: number,"id"?: string,"line_no"?: number,"memo"?: string | null,"party_id"?: string | null,"party_type"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "journal_lines_company_id_account_id_fkey"
      columns: ["company_id","account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "journal_lines_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "journal_lines_company_id_counterparty_branch_id_fkey"
      columns: ["company_id","counterparty_branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "journal_lines_company_id_entry_id_fkey"
      columns: ["company_id","entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "journal_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"leave_balances": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"employee_id": string,"entitled": number,"id": string,"leave_type_id": string,"updated_at": string,"updated_by": string | null,"used": number,"year": number
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"employee_id": string,"entitled": number,"id"?: string,"leave_type_id": string,"updated_at"?: string,"updated_by"?: string | null,"used"?: number,"year": number
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"employee_id"?: string,"entitled"?: number,"id"?: string,"leave_type_id"?: string,"updated_at"?: string,"updated_by"?: string | null,"used"?: number,"year"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "leave_balances_company_id_employee_id_fkey"
      columns: ["company_id","employee_id"]
isOneToOne: false
      referencedRelation: "employees"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "leave_balances_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "leave_balances_company_id_leave_type_id_fkey"
      columns: ["company_id","leave_type_id"]
isOneToOne: false
      referencedRelation: "leave_types"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"leave_types": {
                  Row: {
                    "annual_days": number | null,"code": string,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"is_active": boolean,"name_ar": string,"name_en": string | null,"paid": boolean,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "annual_days"?: number | null,"code": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar": string,"name_en"?: string | null,"paid"?: boolean,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "annual_days"?: number | null,"code"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar"?: string,"name_en"?: string | null,"paid"?: boolean,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "leave_types_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"member_branches": {
                  Row: {
                    "branch_id": string,"company_id": string,"created_at": string,"member_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"company_id": string,"created_at"?: string,"member_id": string
                  }
                  Update: {
                    "branch_id"?: string,"company_id"?: string,"created_at"?: string,"member_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "member_branches_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "member_branches_company_id_member_id_fkey"
      columns: ["company_id","member_id"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"opening_import_batches": {
                  Row: {
                    "batch_count": number,"batch_no": number,"company_id": string,"created_at": string,"created_by": string,"entry_id": string,"fiscal_year_id": string,"import_id": string,"result": NonNullable<Json>,"row_count": number,"rows_md5": string,"undone_at": string | null,"undone_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "batch_count": number,"batch_no": number,"company_id": string,"created_at"?: string,"created_by": string,"entry_id": string,"fiscal_year_id": string,"import_id": string,"result": NonNullable<Json>,"row_count": number,"rows_md5": string,"undone_at"?: string | null,"undone_by"?: string | null
                  }
                  Update: {
                    "batch_count"?: number,"batch_no"?: number,"company_id"?: string,"created_at"?: string,"created_by"?: string,"entry_id"?: string,"fiscal_year_id"?: string,"import_id"?: string,"result"?: NonNullable<Json>,"row_count"?: number,"rows_md5"?: string,"undone_at"?: string | null,"undone_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "opening_import_batches_company_id_entry_id_fkey"
      columns: ["company_id","entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "opening_import_batches_company_id_fiscal_year_id_fkey"
      columns: ["company_id","fiscal_year_id"]
isOneToOne: false
      referencedRelation: "fiscal_years"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "opening_import_batches_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"party_categories": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"id": string,"is_active": boolean,"kind": string,"name_ar": string,"name_en": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"kind": string,"name_ar": string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"kind"?: string,"name_ar"?: string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "party_categories_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"pay_components": {
                  Row: {
                    "calc": string,"code": string,"company_id": string,"created_at": string,"created_by": string | null,"expense_account_id": string | null,"id": string,"is_active": boolean,"kind": string,"liability_account_id": string | null,"name_ar": string,"rate": number,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "calc": string,"code": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"expense_account_id"?: string | null,"id"?: string,"is_active"?: boolean,"kind": string,"liability_account_id"?: string | null,"name_ar": string,"rate"?: number,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "calc"?: string,"code"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"expense_account_id"?: string | null,"id"?: string,"is_active"?: boolean,"kind"?: string,"liability_account_id"?: string | null,"name_ar"?: string,"rate"?: number,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "pay_components_company_id_expense_account_id_fkey"
      columns: ["company_id","expense_account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pay_components_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "pay_components_company_id_liability_account_id_fkey"
      columns: ["company_id","liability_account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"payroll_adjustments": {
                  Row: {
                    "amount": number,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"kind": string,"line_id": string,"reason": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"kind": string,"line_id": string,"reason": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "amount"?: number,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"kind"?: string,"line_id"?: string,"reason"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "payroll_adjustments_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "payroll_adjustments_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: false
      referencedRelation: "payroll_lines"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"payroll_lines": {
                  Row: {
                    "absence": number,"absent_days": number,"adjustments": number,"advances": number,"allowances": number,"basic": number,"branch_id": string,"company_id": string,"components": NonNullable<Json>,"created_at": string,"created_by": string | null,"days_served": number,"deductions": number,"employee_id": string,"employer_contributions": number,"id": string,"late": number,"late_minutes": number,"net": number,"overtime": number,"overtime_hours": number,"paid_amount": number,"run_id": string,"salary_basic": number,"salary_currency": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "absence"?: number,"absent_days"?: number,"adjustments"?: number,"advances"?: number,"allowances"?: number,"basic"?: number,"branch_id": string,"company_id": string,"components"?: NonNullable<Json>,"created_at"?: string,"created_by"?: string | null,"days_served"?: number,"deductions"?: number,"employee_id": string,"employer_contributions"?: number,"id"?: string,"late"?: number,"late_minutes"?: number,"net"?: number,"overtime"?: number,"overtime_hours"?: number,"paid_amount"?: number,"run_id": string,"salary_basic"?: number,"salary_currency"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "absence"?: number,"absent_days"?: number,"adjustments"?: number,"advances"?: number,"allowances"?: number,"basic"?: number,"branch_id"?: string,"company_id"?: string,"components"?: NonNullable<Json>,"created_at"?: string,"created_by"?: string | null,"days_served"?: number,"deductions"?: number,"employee_id"?: string,"employer_contributions"?: number,"id"?: string,"late"?: number,"late_minutes"?: number,"net"?: number,"overtime"?: number,"overtime_hours"?: number,"paid_amount"?: number,"run_id"?: string,"salary_basic"?: number,"salary_currency"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "payroll_lines_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_lines_company_id_employee_id_fkey"
      columns: ["company_id","employee_id"]
isOneToOne: false
      referencedRelation: "employees"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "payroll_lines_company_id_run_id_fkey"
      columns: ["company_id","run_id"]
isOneToOne: false
      referencedRelation: "payroll_runs"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"payroll_payment_lines": {
                  Row: {
                    "amount": number,"branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"line_id": string,"payment_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"line_id": string,"payment_id": string
                  }
                  Update: {
                    "amount"?: number,"branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"line_id"?: string,"payment_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "payroll_payment_lines_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_payment_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "payroll_payment_lines_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: false
      referencedRelation: "payroll_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_payment_lines_company_id_payment_id_fkey"
      columns: ["company_id","payment_id"]
isOneToOne: false
      referencedRelation: "payroll_payments"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"payroll_payments": {
                  Row: {
                    "amount": number,"branch_id": string,"cancelled_at": string | null,"cash_account_id": string,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"run_id": string,"status": string,"updated_at": string,"updated_by": string | null,"voucher_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"branch_id": string,"cancelled_at"?: string | null,"cash_account_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"run_id": string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"voucher_id"?: string | null
                  }
                  Update: {
                    "amount"?: number,"branch_id"?: string,"cancelled_at"?: string | null,"cash_account_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"run_id"?: string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"voucher_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "payroll_payments_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_payments_company_id_cash_account_id_fkey"
      columns: ["company_id","cash_account_id"]
isOneToOne: false
      referencedRelation: "cash_accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_payments_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "payroll_payments_company_id_run_id_fkey"
      columns: ["company_id","run_id"]
isOneToOne: false
      referencedRelation: "payroll_runs"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_payments_company_id_voucher_id_fkey"
      columns: ["company_id","voucher_id"]
isOneToOne: true
      referencedRelation: "vouchers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"payroll_runs": {
                  Row: {
                    "approved_at": string | null,"approved_by": string | null,"branch_id": string | null,"cancel_reason": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"company_id": string,"corrects_run_id": string | null,"created_at": string,"created_by": string | null,"entry_id": string | null,"exchange_rate": number | null,"id": string,"kind": string,"month": string,"number": string,"reason": string | null,"seller_snapshot": Json | null,"status": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "approved_at"?: string | null,"approved_by"?: string | null,"branch_id"?: string | null,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"company_id": string,"corrects_run_id"?: string | null,"created_at"?: string,"created_by"?: string | null,"entry_id"?: string | null,"exchange_rate"?: number | null,"id"?: string,"kind"?: string,"month": string,"number": string,"reason"?: string | null,"seller_snapshot"?: Json | null,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "approved_at"?: string | null,"approved_by"?: string | null,"branch_id"?: string | null,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"company_id"?: string,"corrects_run_id"?: string | null,"created_at"?: string,"created_by"?: string | null,"entry_id"?: string | null,"exchange_rate"?: number | null,"id"?: string,"kind"?: string,"month"?: string,"number"?: string,"reason"?: string | null,"seller_snapshot"?: Json | null,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "payroll_runs_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_runs_company_id_corrects_run_id_fkey"
      columns: ["company_id","corrects_run_id"]
isOneToOne: false
      referencedRelation: "payroll_runs"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_runs_company_id_entry_id_fkey"
      columns: ["company_id","entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "payroll_runs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"plans": {
                  Row: {
                    "code": string,"created_at": string,"currency": string,"extra_branch_monthly": number | null,"extra_user_monthly": number | null,"is_active": boolean,"max_branches": number,"max_terminals": number | null,"max_users": number | null,"name": string,"name_en": string | null,"price_monthly": number,"price_yearly": number | null,"sort": number,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "code": string,"created_at"?: string,"currency"?: string,"extra_branch_monthly"?: number | null,"extra_user_monthly"?: number | null,"is_active"?: boolean,"max_branches": number,"max_terminals"?: number | null,"max_users"?: number | null,"name": string,"name_en"?: string | null,"price_monthly"?: number,"price_yearly"?: number | null,"sort"?: number,"updated_at"?: string
                  }
                  Update: {
                    "code"?: string,"created_at"?: string,"currency"?: string,"extra_branch_monthly"?: number | null,"extra_user_monthly"?: number | null,"is_active"?: boolean,"max_branches"?: number,"max_terminals"?: number | null,"max_users"?: number | null,"name"?: string,"name_en"?: string | null,"price_monthly"?: number,"price_yearly"?: number | null,"sort"?: number,"updated_at"?: string
                  }
                  Relationships: [
                  ]
                },"platform_admins": {
                  Row: {
                    "created_at": string,"created_by": string | null,"user_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"created_by"?: string | null,"user_id": string
                  }
                  Update: {
                    "created_at"?: string,"created_by"?: string | null,"user_id"?: string
                  }
                  Relationships: [
                  ]
                },"pos_cash_movements": {
                  Row: {
                    "amount": number,"branch_id": string,"client_created_at": string,"company_id": string,"counter_account_id": string,"created_at": string,"created_by": string | null,"id": string,"journal_entry_id": string,"kind": string,"member_id": string,"reason": string | null,"shift_client_uuid": string,"shift_id": string | null,"terminal_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"branch_id": string,"client_created_at": string,"company_id": string,"counter_account_id": string,"created_at"?: string,"created_by"?: string | null,"id": string,"journal_entry_id": string,"kind": string,"member_id": string,"reason"?: string | null,"shift_client_uuid": string,"shift_id"?: string | null,"terminal_id": string
                  }
                  Update: {
                    "amount"?: number,"branch_id"?: string,"client_created_at"?: string,"company_id"?: string,"counter_account_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"journal_entry_id"?: string,"kind"?: string,"member_id"?: string,"reason"?: string | null,"shift_client_uuid"?: string,"shift_id"?: string | null,"terminal_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "pos_cash_movements_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_cash_movements_company_id_counter_account_id_fkey"
      columns: ["company_id","counter_account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_cash_movements_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "pos_cash_movements_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_cash_movements_company_id_member_id_fkey"
      columns: ["company_id","member_id"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_cash_movements_company_id_shift_id_fkey"
      columns: ["company_id","shift_id"]
isOneToOne: false
      referencedRelation: "pos_shifts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_cash_movements_company_id_terminal_id_fkey"
      columns: ["company_id","terminal_id"]
isOneToOne: false
      referencedRelation: "pos_terminals"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"pos_quick_buttons": {
                  Row: {
                    "branch_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"item_id": string,"item_unit_id": string | null,"label": string | null,"position": number,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_id": string,"item_unit_id"?: string | null,"label"?: string | null,"position": number,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "branch_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_id"?: string,"item_unit_id"?: string | null,"label"?: string | null,"position"?: number,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "pos_quick_buttons_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_quick_buttons_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "pos_quick_buttons_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_quick_buttons_company_id_item_id_item_unit_id_fkey"
      columns: ["company_id","item_id","item_unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","id"]
    }
                  ]
                },"pos_shift_refund_claims": {
                  Row: {
                    "amount": number,"branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"payment_id": string,"return_id": string,"shift_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"payment_id": string,"return_id": string,"shift_id": string
                  }
                  Update: {
                    "amount"?: number,"branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"payment_id"?: string,"return_id"?: string,"shift_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "pos_shift_refund_claims_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_shift_refund_claims_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "pos_shift_refund_claims_company_id_return_id_fkey"
      columns: ["company_id","return_id"]
isOneToOne: false
      referencedRelation: "sales_returns"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_shift_refund_claims_company_id_shift_id_fkey"
      columns: ["company_id","shift_id"]
isOneToOne: false
      referencedRelation: "pos_shifts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_shift_refund_claims_payment_id_fkey"
      columns: ["payment_id"]
isOneToOne: true
      referencedRelation: "document_payments"
      referencedColumns: ["id"]
    }
                  ]
                },"pos_shifts": {
                  Row: {
                    "branch_id": string,"cash_account_id": string,"cashier_member_id": string,"closed_at": string | null,"closed_by_member_id": string | null,"company_id": string,"counted_cash": number | null,"created_at": string,"created_by": string | null,"device_expected_cash": number | null,"expected_cash": number | null,"id": string,"late_cash": number,"opened_at": string,"opening_cash": number,"over_short_entry_id": string | null,"refund_cash": number | null,"status": string,"terminal_id": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"cash_account_id": string,"cashier_member_id": string,"closed_at"?: string | null,"closed_by_member_id"?: string | null,"company_id": string,"counted_cash"?: number | null,"created_at"?: string,"created_by"?: string | null,"device_expected_cash"?: number | null,"expected_cash"?: number | null,"id": string,"late_cash"?: number,"opened_at": string,"opening_cash": number,"over_short_entry_id"?: string | null,"refund_cash"?: number | null,"status"?: string,"terminal_id": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "branch_id"?: string,"cash_account_id"?: string,"cashier_member_id"?: string,"closed_at"?: string | null,"closed_by_member_id"?: string | null,"company_id"?: string,"counted_cash"?: number | null,"created_at"?: string,"created_by"?: string | null,"device_expected_cash"?: number | null,"expected_cash"?: number | null,"id"?: string,"late_cash"?: number,"opened_at"?: string,"opening_cash"?: number,"over_short_entry_id"?: string | null,"refund_cash"?: number | null,"status"?: string,"terminal_id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "pos_shifts_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_shifts_company_id_cash_account_id_fkey"
      columns: ["company_id","cash_account_id"]
isOneToOne: false
      referencedRelation: "cash_accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_shifts_company_id_cashier_member_id_fkey"
      columns: ["company_id","cashier_member_id"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_shifts_company_id_closed_by_member_id_fkey"
      columns: ["company_id","closed_by_member_id"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_shifts_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "pos_shifts_company_id_over_short_entry_id_fkey"
      columns: ["company_id","over_short_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_shifts_company_id_terminal_id_fkey"
      columns: ["company_id","terminal_id"]
isOneToOne: false
      referencedRelation: "pos_terminals"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"pos_terminals": {
                  Row: {
                    "approved_at": string | null,"approved_by": string | null,"branch_id": string,"code": string,"company_id": string,"created_at": string,"created_by": string | null,"device_fingerprint": string | null,"id": string,"last_seen_at": string | null,"last_sync_at": string | null,"name": string,"status": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "approved_at"?: string | null,"approved_by"?: string | null,"branch_id": string,"code": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"device_fingerprint"?: string | null,"id"?: string,"last_seen_at"?: string | null,"last_sync_at"?: string | null,"name": string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "approved_at"?: string | null,"approved_by"?: string | null,"branch_id"?: string,"code"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"device_fingerprint"?: string | null,"id"?: string,"last_seen_at"?: string | null,"last_sync_at"?: string | null,"name"?: string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "pos_terminals_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "pos_terminals_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"price_lists": {
                  Row: {
                    "company_id": string,"created_at": string,"created_by": string | null,"id": string,"is_active": boolean,"is_default": boolean,"name_ar": string,"name_en": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"is_default"?: boolean,"name_ar": string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"is_default"?: boolean,"name_ar"?: string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "price_lists_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"profiles": {
                  Row: {
                    "created_at": string,"full_name": string | null,"last_company_id": string | null,"locale": string,"phone": string | null,"updated_at": string,"user_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"full_name"?: string | null,"last_company_id"?: string | null,"locale"?: string,"phone"?: string | null,"updated_at"?: string,"user_id": string
                  }
                  Update: {
                    "created_at"?: string,"full_name"?: string | null,"last_company_id"?: string | null,"locale"?: string,"phone"?: string | null,"updated_at"?: string,"user_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "profiles_last_company_id_fkey"
      columns: ["last_company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"purchase_claim_lines": {
                  Row: {
                    "base_qty": number,"base_unit_id": string,"claim_id": string,"company_id": string,"expense_base": number,"factor": number,"goods_base": number,"id": string,"invoice_line_id": string,"item_id": string,"line_no": number,"net": number,"qty": number,"reason": string,"tax_amount": number,"unit_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"base_unit_id": string,"claim_id": string,"company_id": string,"expense_base": number,"factor": number,"goods_base": number,"id"?: string,"invoice_line_id": string,"item_id": string,"line_no": number,"net": number,"qty": number,"reason": string,"tax_amount": number,"unit_id": string
                  }
                  Update: {
                    "base_qty"?: number,"base_unit_id"?: string,"claim_id"?: string,"company_id"?: string,"expense_base"?: number,"factor"?: number,"goods_base"?: number,"id"?: string,"invoice_line_id"?: string,"item_id"?: string,"line_no"?: number,"net"?: number,"qty"?: number,"reason"?: string,"tax_amount"?: number,"unit_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_claim_lines_company_id_base_unit_id_fkey"
      columns: ["company_id","base_unit_id"]
isOneToOne: false
      referencedRelation: "units"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claim_lines_company_id_claim_id_fkey"
      columns: ["company_id","claim_id"]
isOneToOne: false
      referencedRelation: "purchase_claims"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claim_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_claim_lines_company_id_invoice_line_id_fkey"
      columns: ["company_id","invoice_line_id"]
isOneToOne: false
      referencedRelation: "purchase_invoice_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claim_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claim_lines_company_id_unit_id_fkey"
      columns: ["company_id","unit_id"]
isOneToOne: false
      referencedRelation: "units"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_claim_settlements": {
                  Row: {
                    "amount": number,"amount_base": number,"cancel_date": string | null,"cancel_reason": string | null,"cancel_request_id": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"claim_id": string,"client_request_id": string,"company_id": string,"created_at": string,"created_by": string | null,"freight_amount": number,"id": string,"journal_entry_id": string,"line_no": number,"line_shares": NonNullable<Json>,"outcome": string,"purchase_return_id": string | null,"request_hash": string,"reversal_entry_id": string | null,"settle_date": string,"status": string,"supplier_ref": string | null,"tax_amount": number,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"amount_base": number,"cancel_date"?: string | null,"cancel_reason"?: string | null,"cancel_request_id"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"claim_id": string,"client_request_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"freight_amount"?: number,"id"?: string,"journal_entry_id": string,"line_no": number,"line_shares": NonNullable<Json>,"outcome": string,"purchase_return_id"?: string | null,"request_hash": string,"reversal_entry_id"?: string | null,"settle_date": string,"status"?: string,"supplier_ref"?: string | null,"tax_amount": number,"updated_at"?: string
                  }
                  Update: {
                    "amount"?: number,"amount_base"?: number,"cancel_date"?: string | null,"cancel_reason"?: string | null,"cancel_request_id"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"claim_id"?: string,"client_request_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"freight_amount"?: number,"id"?: string,"journal_entry_id"?: string,"line_no"?: number,"line_shares"?: NonNullable<Json>,"outcome"?: string,"purchase_return_id"?: string | null,"request_hash"?: string,"reversal_entry_id"?: string | null,"settle_date"?: string,"status"?: string,"supplier_ref"?: string | null,"tax_amount"?: number,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_claim_settlements_company_id_claim_id_fkey"
      columns: ["company_id","claim_id"]
isOneToOne: false
      referencedRelation: "purchase_claims"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claim_settlements_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_claim_settlements_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claim_settlements_company_id_purchase_return_id_fkey"
      columns: ["company_id","purchase_return_id"]
isOneToOne: false
      referencedRelation: "purchase_returns"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claim_settlements_company_id_reversal_entry_id_fkey"
      columns: ["company_id","reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_claims": {
                  Row: {
                    "adjust_entry_id": string | null,"amount_base": number,"branch_id": string,"cancel_date": string | null,"cancel_reason": string | null,"cancel_request_id": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"claim_date": string,"claims_account_id": string,"client_request_id": string,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"exchange_rate": number,"freight_amount": number,"goods_amount": number,"id": string,"includes_expenses": boolean,"invoice_id": string,"journal_entry_id": string | null,"notes": string | null,"number": string,"open_amount": number,"open_base": number,"open_freight": number,"open_tax": number,"party_snapshot": Json | null,"request_hash": string,"reversal_entry_id": string | null,"status": string,"supplier_id": string,"tax_amount": number,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "adjust_entry_id"?: string | null,"amount_base": number,"branch_id": string,"cancel_date"?: string | null,"cancel_reason"?: string | null,"cancel_request_id"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"claim_date": string,"claims_account_id": string,"client_request_id": string,"company_id": string,"created_at": string,"created_by"?: string | null,"currency": string,"exchange_rate": number,"freight_amount"?: number,"goods_amount": number,"id"?: string,"includes_expenses"?: boolean,"invoice_id": string,"journal_entry_id"?: string | null,"notes"?: string | null,"number": string,"open_amount": number,"open_base": number,"open_freight"?: number,"open_tax": number,"party_snapshot"?: Json | null,"request_hash": string,"reversal_entry_id"?: string | null,"status": string,"supplier_id": string,"tax_amount": number,"updated_at"?: string
                  }
                  Update: {
                    "adjust_entry_id"?: string | null,"amount_base"?: number,"branch_id"?: string,"cancel_date"?: string | null,"cancel_reason"?: string | null,"cancel_request_id"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"claim_date"?: string,"claims_account_id"?: string,"client_request_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"exchange_rate"?: number,"freight_amount"?: number,"goods_amount"?: number,"id"?: string,"includes_expenses"?: boolean,"invoice_id"?: string,"journal_entry_id"?: string | null,"notes"?: string | null,"number"?: string,"open_amount"?: number,"open_base"?: number,"open_freight"?: number,"open_tax"?: number,"party_snapshot"?: Json | null,"request_hash"?: string,"reversal_entry_id"?: string | null,"status"?: string,"supplier_id"?: string,"tax_amount"?: number,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_claims_company_id_adjust_entry_id_fkey"
      columns: ["company_id","adjust_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claims_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claims_company_id_claims_account_id_fkey"
      columns: ["company_id","claims_account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claims_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_claims_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "purchase_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claims_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claims_company_id_reversal_entry_id_fkey"
      columns: ["company_id","reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_claims_company_id_supplier_id_fkey"
      columns: ["company_id","supplier_id"]
isOneToOne: false
      referencedRelation: "suppliers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_cost_spreads": {
                  Row: {
                    "amount": number,"arrived_qty": number,"branch_id": string,"cogs_amount": number,"company_id": string,"component": string,"cost_version": number,"created_at": string,"created_by": string | null,"id": string,"invoice_id": string,"line_id": string,"live_qty": number,"open_qty": number,"received_amount": number,"returned_qty": number,"source_id": string,"source_type": string,"spread_date": string,"transit_amount": number,"undo": boolean
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"arrived_qty": number,"branch_id": string,"cogs_amount": number,"company_id": string,"component": string,"cost_version": number,"created_at": string,"created_by"?: string | null,"id"?: string,"invoice_id": string,"line_id": string,"live_qty": number,"open_qty": number,"received_amount": number,"returned_qty": number,"source_id": string,"source_type": string,"spread_date": string,"transit_amount": number,"undo"?: boolean
                  }
                  Update: {
                    "amount"?: number,"arrived_qty"?: number,"branch_id"?: string,"cogs_amount"?: number,"company_id"?: string,"component"?: string,"cost_version"?: number,"created_at"?: string,"created_by"?: string | null,"id"?: string,"invoice_id"?: string,"line_id"?: string,"live_qty"?: number,"open_qty"?: number,"received_amount"?: number,"returned_qty"?: number,"source_id"?: string,"source_type"?: string,"spread_date"?: string,"transit_amount"?: number,"undo"?: boolean
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_cost_spreads_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_cost_spreads_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_cost_spreads_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "purchase_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_cost_spreads_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: false
      referencedRelation: "purchase_invoice_lines"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_expenses": {
                  Row: {
                    "account_id": string,"amount": number,"amount_base": number,"attachment_path": string | null,"branch_id": string,"cancel_date": string | null,"cancel_reason": string | null,"cancel_request_id": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"client_request_id": string,"company_id": string,"created_at": string,"created_by": string,"currency": string,"description": string | null,"document_date": string | null,"due_date": string | null,"exchange_rate": number,"expense_date": string,"id": string,"journal_entry_id": string,"known_due_date": string | null,"number": string,"reference": string | null,"request_hash": string,"reversal_entry_id": string | null,"status": string,"supplier_id": string,"tax_amount": number,"tax_base": number,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "account_id": string,"amount": number,"amount_base": number,"attachment_path"?: string | null,"branch_id": string,"cancel_date"?: string | null,"cancel_reason"?: string | null,"cancel_request_id"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id": string,"company_id": string,"created_at": string,"created_by": string,"currency": string,"description"?: string | null,"document_date"?: string | null,"due_date"?: string | null,"exchange_rate": number,"expense_date": string,"id": string,"journal_entry_id": string,"known_due_date"?: never,"number": string,"reference"?: string | null,"request_hash": string,"reversal_entry_id"?: string | null,"status"?: string,"supplier_id": string,"tax_amount": number,"tax_base": number,"updated_at"?: string
                  }
                  Update: {
                    "account_id"?: string,"amount"?: number,"amount_base"?: number,"attachment_path"?: string | null,"branch_id"?: string,"cancel_date"?: string | null,"cancel_reason"?: string | null,"cancel_request_id"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string,"currency"?: string,"description"?: string | null,"document_date"?: string | null,"due_date"?: string | null,"exchange_rate"?: number,"expense_date"?: string,"id"?: string,"journal_entry_id"?: string,"known_due_date"?: never,"number"?: string,"reference"?: string | null,"request_hash"?: string,"reversal_entry_id"?: string | null,"status"?: string,"supplier_id"?: string,"tax_amount"?: number,"tax_base"?: number,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_expenses_company_id_account_id_fkey"
      columns: ["company_id","account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_expenses_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_expenses_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_expenses_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: true
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_expenses_company_id_reversal_entry_id_fkey"
      columns: ["company_id","reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_expenses_company_id_supplier_id_fkey"
      columns: ["company_id","supplier_id"]
isOneToOne: false
      referencedRelation: "suppliers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_invoice_extra_costs": {
                  Row: {
                    "account_id": string,"amount": number,"cash_account_id": string | null,"company_id": string,"currency": string,"description": string | null,"id": string,"invoice_id": string,"line_no": number,"paid_by": string
                  }
                  ComputedFields: never
                  Insert: {
                    "account_id": string,"amount": number,"cash_account_id"?: string | null,"company_id": string,"currency"?: string,"description"?: string | null,"id"?: string,"invoice_id": string,"line_no": number,"paid_by": string
                  }
                  Update: {
                    "account_id"?: string,"amount"?: number,"cash_account_id"?: string | null,"company_id"?: string,"currency"?: string,"description"?: string | null,"id"?: string,"invoice_id"?: string,"line_no"?: number,"paid_by"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_invoice_extra_costs_company_id_account_id_fkey"
      columns: ["company_id","account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoice_extra_costs_company_id_cash_account_id_fkey"
      columns: ["company_id","cash_account_id"]
isOneToOne: false
      referencedRelation: "cash_accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoice_extra_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_invoice_extra_costs_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "purchase_invoices"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_invoice_lines": {
                  Row: {
                    "allocated_extra_cost_base": number | null,"base_qty": number,"batch_id": string | null,"batch_no": string | null,"company_id": string,"discount": number,"discount_amount": number,"expiry_date": string | null,"factor": number,"gross": number,"id": string,"invoice_id": string,"item_id": string,"line_no": number,"line_total": number,"net": number,"note": string | null,"order_line_id": string | null,"qty": number,"tax_amount": number,"tax_id": string | null,"tax_inclusive": boolean | null,"tax_rate": number | null,"unit_cost": number,"unit_cost_base": number | null,"unit_id": string,"warehouse_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "allocated_extra_cost_base"?: number | null,"base_qty": number,"batch_id"?: string | null,"batch_no"?: string | null,"company_id": string,"discount"?: number,"discount_amount"?: number,"expiry_date"?: string | null,"factor": number,"gross": number,"id"?: string,"invoice_id": string,"item_id": string,"line_no": number,"line_total": number,"net": number,"note"?: string | null,"order_line_id"?: string | null,"qty": number,"tax_amount"?: number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_cost": number,"unit_cost_base"?: number | null,"unit_id": string,"warehouse_id"?: string | null
                  }
                  Update: {
                    "allocated_extra_cost_base"?: number | null,"base_qty"?: number,"batch_id"?: string | null,"batch_no"?: string | null,"company_id"?: string,"discount"?: number,"discount_amount"?: number,"expiry_date"?: string | null,"factor"?: number,"gross"?: number,"id"?: string,"invoice_id"?: string,"item_id"?: string,"line_no"?: number,"line_total"?: number,"net"?: number,"note"?: string | null,"order_line_id"?: string | null,"qty"?: number,"tax_amount"?: number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_cost"?: number,"unit_cost_base"?: number | null,"unit_id"?: string,"warehouse_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_invoice_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_invoice_lines_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "purchase_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoice_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "purchase_invoice_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoice_lines_company_id_item_id_unit_id_fkey"
      columns: ["company_id","item_id","unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","unit_id"]
    },{
      foreignKeyName: "purchase_invoice_lines_company_id_order_line_id_fkey"
      columns: ["company_id","order_line_id"]
isOneToOne: false
      referencedRelation: "purchase_order_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoice_lines_company_id_tax_id_fkey"
      columns: ["company_id","tax_id"]
isOneToOne: false
      referencedRelation: "taxes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoice_lines_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_invoice_receipts": {
                  Row: {
                    "branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"invoice_id": string,"ordered_qty": number,"received_qty": number,"short_qty": number,"status": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"invoice_id": string,"ordered_qty": number,"received_qty"?: number,"short_qty"?: number,"status": string,"updated_at"?: string
                  }
                  Update: {
                    "branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"invoice_id"?: string,"ordered_qty"?: number,"received_qty"?: number,"short_qty"?: number,"status"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_invoice_receipts_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoice_receipts_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_invoice_receipts_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "purchase_invoices"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_invoices": {
                  Row: {
                    "balance_due": number,"bill_of_lading": string | null,"branch_id": string,"cancel_reason": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"customs_declaration_no": string | null,"discount_total": number,"draft_payments": Json | null,"due_date": string | null,"exchange_rate": number | null,"expected_arrival_date": string | null,"extra_costs_total": number,"id": string,"incoterm": string | null,"invoice_date": string | null,"is_import": boolean,"journal_entry_id": string | null,"known_due_date": string | null,"notes": string | null,"number": string | null,"order_id": string | null,"paid_amount": number,"party_snapshot": Json | null,"post_request_id": string | null,"posted_at": string | null,"posted_by": string | null,"receipt_mode": string,"request_hash": string | null,"request_id": string | null,"reversal_entry_id": string | null,"status": string,"subtotal": number,"supplier_extra_amount": number,"supplier_id": string,"supplier_invoice_date": string | null,"supplier_invoice_no": string | null,"tax_total": number,"total": number,"total_base": number | null,"transit_account_id": string | null,"updated_at": string,"updated_by": string | null,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "balance_due"?: number,"bill_of_lading"?: string | null,"branch_id": string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"customs_declaration_no"?: string | null,"discount_total"?: number,"draft_payments"?: Json | null,"due_date"?: string | null,"exchange_rate"?: number | null,"expected_arrival_date"?: string | null,"extra_costs_total"?: number,"id"?: string,"incoterm"?: string | null,"invoice_date"?: string | null,"is_import"?: boolean,"journal_entry_id"?: string | null,"known_due_date"?: never,"notes"?: string | null,"number"?: string | null,"order_id"?: string | null,"paid_amount"?: number,"party_snapshot"?: Json | null,"post_request_id"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"receipt_mode"?: string,"request_hash"?: string | null,"request_id"?: string | null,"reversal_entry_id"?: string | null,"status"?: string,"subtotal"?: number,"supplier_extra_amount"?: number,"supplier_id": string,"supplier_invoice_date"?: string | null,"supplier_invoice_no"?: string | null,"tax_total"?: number,"total"?: number,"total_base"?: number | null,"transit_account_id"?: string | null,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id": string
                  }
                  Update: {
                    "balance_due"?: number,"bill_of_lading"?: string | null,"branch_id"?: string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"customs_declaration_no"?: string | null,"discount_total"?: number,"draft_payments"?: Json | null,"due_date"?: string | null,"exchange_rate"?: number | null,"expected_arrival_date"?: string | null,"extra_costs_total"?: number,"id"?: string,"incoterm"?: string | null,"invoice_date"?: string | null,"is_import"?: boolean,"journal_entry_id"?: string | null,"known_due_date"?: never,"notes"?: string | null,"number"?: string | null,"order_id"?: string | null,"paid_amount"?: number,"party_snapshot"?: Json | null,"post_request_id"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"receipt_mode"?: string,"request_hash"?: string | null,"request_id"?: string | null,"reversal_entry_id"?: string | null,"status"?: string,"subtotal"?: number,"supplier_extra_amount"?: number,"supplier_id"?: string,"supplier_invoice_date"?: string | null,"supplier_invoice_no"?: string | null,"tax_total"?: number,"total"?: number,"total_base"?: number | null,"transit_account_id"?: string | null,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_invoices_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoices_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_invoices_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoices_company_id_order_id_fkey"
      columns: ["company_id","order_id"]
isOneToOne: false
      referencedRelation: "purchase_orders"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoices_company_id_reversal_entry_id_fkey"
      columns: ["company_id","reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoices_company_id_supplier_id_fkey"
      columns: ["company_id","supplier_id"]
isOneToOne: false
      referencedRelation: "suppliers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoices_company_id_transit_account_id_fkey"
      columns: ["company_id","transit_account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_invoices_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_line_costs": {
                  Row: {
                    "company_id": string,"cost_version": number,"created_at": string,"created_by": string | null,"expense_total": number,"expense_transit": number,"goods_total": number,"goods_transit": number,"line_id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"cost_version"?: number,"created_at"?: string,"created_by"?: string | null,"expense_total"?: number,"expense_transit"?: number,"goods_total": number,"goods_transit": number,"line_id": string,"updated_at"?: string
                  }
                  Update: {
                    "company_id"?: string,"cost_version"?: number,"created_at"?: string,"created_by"?: string | null,"expense_total"?: number,"expense_transit"?: number,"goods_total"?: number,"goods_transit"?: number,"line_id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_line_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_line_costs_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: false
      referencedRelation: "purchase_line_receipts"
      referencedColumns: ["company_id","line_id"]
    }
                  ]
                },"purchase_line_receipts": {
                  Row: {
                    "branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"invoice_id": string,"item_id": string,"line_id": string,"open_qty": number | null,"ordered_qty": number,"received_qty": number,"short_qty": number,"updated_at": string,"warehouse_id": string,"weight_kg": number | null
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"invoice_id": string,"item_id": string,"line_id": string,"open_qty"?: never,"ordered_qty": number,"received_qty"?: number,"short_qty"?: number,"updated_at"?: string,"warehouse_id": string,"weight_kg"?: number | null
                  }
                  Update: {
                    "branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"invoice_id"?: string,"item_id"?: string,"line_id"?: string,"open_qty"?: never,"ordered_qty"?: number,"received_qty"?: number,"short_qty"?: number,"updated_at"?: string,"warehouse_id"?: string,"weight_kg"?: number | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_line_receipts_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_line_receipts_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_line_receipts_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "purchase_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_line_receipts_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_line_receipts_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: false
      referencedRelation: "purchase_invoice_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_line_receipts_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_order_lines": {
                  Row: {
                    "base_qty": number,"company_id": string,"factor": number,"id": string,"in_transit_qty": number,"item_id": string,"line_no": number,"note": string | null,"order_id": string,"qty": number,"received_qty": number,"unit_cost": number | null,"unit_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"company_id": string,"factor": number,"id"?: string,"in_transit_qty"?: number,"item_id": string,"line_no": number,"note"?: string | null,"order_id": string,"qty": number,"received_qty"?: number,"unit_cost"?: number | null,"unit_id": string
                  }
                  Update: {
                    "base_qty"?: number,"company_id"?: string,"factor"?: number,"id"?: string,"in_transit_qty"?: number,"item_id"?: string,"line_no"?: number,"note"?: string | null,"order_id"?: string,"qty"?: number,"received_qty"?: number,"unit_cost"?: number | null,"unit_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_order_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_order_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_order_lines_company_id_item_id_unit_id_fkey"
      columns: ["company_id","item_id","unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","unit_id"]
    },{
      foreignKeyName: "purchase_order_lines_company_id_order_id_fkey"
      columns: ["company_id","order_id"]
isOneToOne: false
      referencedRelation: "purchase_orders"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_orders": {
                  Row: {
                    "branch_id": string,"client_request_id": string | null,"close_reason": string | null,"closed_at": string | null,"closed_by": string | null,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"expected_date": string | null,"id": string,"notes": string | null,"number": string,"order_date": string,"party_snapshot": Json | null,"request_hash": string | null,"seller_snapshot": Json | null,"source": string,"status": string,"supplier_id": string,"updated_at": string,"updated_by": string | null,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"client_request_id"?: string | null,"close_reason"?: string | null,"closed_at"?: string | null,"closed_by"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"expected_date"?: string | null,"id"?: string,"notes"?: string | null,"number": string,"order_date": string,"party_snapshot"?: Json | null,"request_hash"?: string | null,"seller_snapshot"?: Json | null,"source"?: string,"status"?: string,"supplier_id": string,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id": string
                  }
                  Update: {
                    "branch_id"?: string,"client_request_id"?: string | null,"close_reason"?: string | null,"closed_at"?: string | null,"closed_by"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"expected_date"?: string | null,"id"?: string,"notes"?: string | null,"number"?: string,"order_date"?: string,"party_snapshot"?: Json | null,"request_hash"?: string | null,"seller_snapshot"?: Json | null,"source"?: string,"status"?: string,"supplier_id"?: string,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_orders_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_orders_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_orders_company_id_supplier_id_fkey"
      columns: ["company_id","supplier_id"]
isOneToOne: false
      referencedRelation: "suppliers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_orders_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_return_lines": {
                  Row: {
                    "base_qty": number,"batch_id": string | null,"company_id": string,"cost_amount": number,"discount": number,"discount_amount": number,"factor": number,"gross": number,"id": string,"item_id": string,"line_no": number,"line_total": number,"net": number,"note": string | null,"original_line_id": string | null,"qty": number,"return_id": string,"tax_amount": number,"tax_id": string | null,"tax_inclusive": boolean | null,"tax_rate": number | null,"unit_cost": number,"unit_cost_base": number,"unit_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"batch_id"?: string | null,"company_id": string,"cost_amount": number,"discount"?: number,"discount_amount"?: number,"factor": number,"gross": number,"id"?: string,"item_id": string,"line_no": number,"line_total": number,"net": number,"note"?: string | null,"original_line_id"?: string | null,"qty": number,"return_id": string,"tax_amount"?: number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_cost": number,"unit_cost_base": number,"unit_id": string
                  }
                  Update: {
                    "base_qty"?: number,"batch_id"?: string | null,"company_id"?: string,"cost_amount"?: number,"discount"?: number,"discount_amount"?: number,"factor"?: number,"gross"?: number,"id"?: string,"item_id"?: string,"line_no"?: number,"line_total"?: number,"net"?: number,"note"?: string | null,"original_line_id"?: string | null,"qty"?: number,"return_id"?: string,"tax_amount"?: number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_cost"?: number,"unit_cost_base"?: number,"unit_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_return_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_return_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "purchase_return_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_return_lines_company_id_item_id_unit_id_fkey"
      columns: ["company_id","item_id","unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","unit_id"]
    },{
      foreignKeyName: "purchase_return_lines_company_id_original_line_id_fkey"
      columns: ["company_id","original_line_id"]
isOneToOne: false
      referencedRelation: "purchase_invoice_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_return_lines_company_id_return_id_fkey"
      columns: ["company_id","return_id"]
isOneToOne: false
      referencedRelation: "purchase_returns"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_return_lines_company_id_tax_id_fkey"
      columns: ["company_id","tax_id"]
isOneToOne: false
      referencedRelation: "taxes"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"purchase_returns": {
                  Row: {
                    "branch_id": string,"cancel_reason": string | null,"cancel_request_id": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"claim_settlement_id": string | null,"cogs_amount": number,"company_id": string,"cost_allocation": Json | null,"created_at": string,"created_by": string | null,"currency": string,"discount_total": number,"exchange_rate": number,"freight_amount": number,"id": string,"inventory_amount": number,"journal_entry_id": string,"kind": string,"notes": string | null,"number": string,"original_invoice_id": string | null,"party_snapshot": Json | null,"request_hash": string,"request_id": string,"return_date": string,"reversal_entry_id": string | null,"status": string,"subtotal": number,"supplier_id": string,"supplier_ref": string | null,"tax_id": string | null,"tax_total": number,"total": number,"total_base": number,"warehouse_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"cancel_reason"?: string | null,"cancel_request_id"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"claim_settlement_id"?: string | null,"cogs_amount"?: number,"company_id": string,"cost_allocation"?: Json | null,"created_at"?: string,"created_by"?: string | null,"currency": string,"discount_total"?: number,"exchange_rate": number,"freight_amount"?: number,"id"?: string,"inventory_amount"?: number,"journal_entry_id": string,"kind": string,"notes"?: string | null,"number": string,"original_invoice_id"?: string | null,"party_snapshot"?: Json | null,"request_hash": string,"request_id": string,"return_date": string,"reversal_entry_id"?: string | null,"status"?: string,"subtotal": number,"supplier_id": string,"supplier_ref"?: string | null,"tax_id"?: string | null,"tax_total"?: number,"total": number,"total_base": number,"warehouse_id"?: string | null
                  }
                  Update: {
                    "branch_id"?: string,"cancel_reason"?: string | null,"cancel_request_id"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"claim_settlement_id"?: string | null,"cogs_amount"?: number,"company_id"?: string,"cost_allocation"?: Json | null,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"discount_total"?: number,"exchange_rate"?: number,"freight_amount"?: number,"id"?: string,"inventory_amount"?: number,"journal_entry_id"?: string,"kind"?: string,"notes"?: string | null,"number"?: string,"original_invoice_id"?: string | null,"party_snapshot"?: Json | null,"request_hash"?: string,"request_id"?: string,"return_date"?: string,"reversal_entry_id"?: string | null,"status"?: string,"subtotal"?: number,"supplier_id"?: string,"supplier_ref"?: string | null,"tax_id"?: string | null,"tax_total"?: number,"total"?: number,"total_base"?: number,"warehouse_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "purchase_returns_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_returns_company_id_claim_settlement_id_fkey"
      columns: ["company_id","claim_settlement_id"]
isOneToOne: false
      referencedRelation: "purchase_claim_settlements"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_returns_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "purchase_returns_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_returns_company_id_original_invoice_id_fkey"
      columns: ["company_id","original_invoice_id"]
isOneToOne: false
      referencedRelation: "purchase_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_returns_company_id_reversal_entry_id_fkey"
      columns: ["company_id","reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_returns_company_id_supplier_id_fkey"
      columns: ["company_id","supplier_id"]
isOneToOne: false
      referencedRelation: "suppliers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_returns_company_id_tax_id_fkey"
      columns: ["company_id","tax_id"]
isOneToOne: false
      referencedRelation: "taxes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "purchase_returns_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"receipt_note_line_costs": {
                  Row: {
                    "company_id": string,"cost_version": number,"created_at": string,"created_by": string | null,"expense_amount": number,"goods_amount": number,"note_line_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"cost_version": number,"created_at"?: string,"created_by"?: string | null,"expense_amount": number,"goods_amount": number,"note_line_id": string
                  }
                  Update: {
                    "company_id"?: string,"cost_version"?: number,"created_at"?: string,"created_by"?: string | null,"expense_amount"?: number,"goods_amount"?: number,"note_line_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "receipt_note_line_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "receipt_note_line_costs_company_id_note_line_id_fkey"
      columns: ["company_id","note_line_id"]
isOneToOne: false
      referencedRelation: "receipt_note_lines"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"receipt_note_lines": {
                  Row: {
                    "base_qty": number,"batch_id": string | null,"company_id": string,"factor": number,"id": string,"invoice_line_id": string,"item_id": string,"line_no": number,"note_id": string,"qty": number,"remaining_base": number,"stock_move_id": string | null,"unit_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"batch_id"?: string | null,"company_id": string,"factor": number,"id"?: string,"invoice_line_id": string,"item_id": string,"line_no": number,"note_id": string,"qty": number,"remaining_base": number,"stock_move_id"?: string | null,"unit_id": string
                  }
                  Update: {
                    "base_qty"?: number,"batch_id"?: string | null,"company_id"?: string,"factor"?: number,"id"?: string,"invoice_line_id"?: string,"item_id"?: string,"line_no"?: number,"note_id"?: string,"qty"?: number,"remaining_base"?: number,"stock_move_id"?: string | null,"unit_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "receipt_note_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "receipt_note_lines_company_id_invoice_line_id_fkey"
      columns: ["company_id","invoice_line_id"]
isOneToOne: false
      referencedRelation: "purchase_invoice_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_note_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "receipt_note_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_note_lines_company_id_note_id_fkey"
      columns: ["company_id","note_id"]
isOneToOne: false
      referencedRelation: "receipt_notes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_note_lines_company_id_stock_move_id_fkey"
      columns: ["company_id","stock_move_id"]
isOneToOne: false
      referencedRelation: "stock_moves"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_note_lines_company_id_stock_move_id_fkey"
      columns: ["company_id","stock_move_id"]
isOneToOne: false
      referencedRelation: "v_stock_moves_costed"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_note_lines_company_id_unit_id_fkey"
      columns: ["company_id","unit_id"]
isOneToOne: false
      referencedRelation: "units"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"receipt_notes": {
                  Row: {
                    "adjust_entry_id": string | null,"branch_id": string,"client_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"delivered_by": string | null,"id": string,"invoice_id": string,"journal_entry_id": string | null,"kind": string,"note_date": string,"notes": string | null,"number": string,"request_hash": string | null,"reversal_entry_id": string | null,"reverse_date": string | null,"reverse_reason": string | null,"reverse_request_id": string | null,"reversed_at": string | null,"reversed_by": string | null,"status": string,"supplier_id": string,"updated_at": string,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "adjust_entry_id"?: string | null,"branch_id": string,"client_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"delivered_by"?: string | null,"id"?: string,"invoice_id": string,"journal_entry_id"?: string | null,"kind": string,"note_date": string,"notes"?: string | null,"number": string,"request_hash"?: string | null,"reversal_entry_id"?: string | null,"reverse_date"?: string | null,"reverse_reason"?: string | null,"reverse_request_id"?: string | null,"reversed_at"?: string | null,"reversed_by"?: string | null,"status"?: string,"supplier_id": string,"updated_at"?: string,"warehouse_id": string
                  }
                  Update: {
                    "adjust_entry_id"?: string | null,"branch_id"?: string,"client_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"delivered_by"?: string | null,"id"?: string,"invoice_id"?: string,"journal_entry_id"?: string | null,"kind"?: string,"note_date"?: string,"notes"?: string | null,"number"?: string,"request_hash"?: string | null,"reversal_entry_id"?: string | null,"reverse_date"?: string | null,"reverse_reason"?: string | null,"reverse_request_id"?: string | null,"reversed_at"?: string | null,"reversed_by"?: string | null,"status"?: string,"supplier_id"?: string,"updated_at"?: string,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "receipt_notes_company_id_adjust_entry_id_fkey"
      columns: ["company_id","adjust_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_notes_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_notes_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "receipt_notes_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "purchase_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_notes_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_notes_company_id_reversal_entry_id_fkey"
      columns: ["company_id","reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_notes_company_id_supplier_id_fkey"
      columns: ["company_id","supplier_id"]
isOneToOne: false
      referencedRelation: "suppliers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "receipt_notes_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"role_permissions": {
                  Row: {
                    "permission": string,"role_code": string
                  }
                  ComputedFields: never
                  Insert: {
                    "permission": string,"role_code": string
                  }
                  Update: {
                    "permission"?: string,"role_code"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "role_permissions_role_code_fkey"
      columns: ["role_code"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["code"]
    }
                  ]
                },"roles": {
                  Row: {
                    "code": string,"name_ar": string,"name_en": string
                  }
                  ComputedFields: never
                  Insert: {
                    "code": string,"name_ar": string,"name_en": string
                  }
                  Update: {
                    "code"?: string,"name_ar"?: string,"name_en"?: string
                  }
                  Relationships: [
                  ]
                },"sales_invoice_deliveries": {
                  Row: {
                    "branch_id": string,"cancelled_qty": number,"company_id": string,"delivered_qty": number,"invoice_id": string,"sold_qty": number,"status": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"cancelled_qty": number,"company_id": string,"delivered_qty": number,"invoice_id": string,"sold_qty": number,"status": string,"updated_at"?: string
                  }
                  Update: {
                    "branch_id"?: string,"cancelled_qty"?: number,"company_id"?: string,"delivered_qty"?: number,"invoice_id"?: string,"sold_qty"?: number,"status"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_invoice_deliveries_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoice_deliveries_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_invoice_deliveries_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_open"
      referencedColumns: ["company_id","invoice_id"]
    },{
      foreignKeyName: "sales_invoice_deliveries_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoices"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"sales_invoice_line_batches": {
                  Row: {
                    "base_qty": number,"batch_id": string,"company_id": string,"id": string,"invoice_id": string,"item_id": string,"line_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"batch_id": string,"company_id": string,"id"?: string,"invoice_id": string,"item_id": string,"line_id": string
                  }
                  Update: {
                    "base_qty"?: number,"batch_id"?: string,"company_id"?: string,"id"?: string,"invoice_id"?: string,"item_id"?: string,"line_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_invoice_line_batches_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_invoice_line_batches_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_open"
      referencedColumns: ["company_id","invoice_id"]
    },{
      foreignKeyName: "sales_invoice_line_batches_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoice_line_batches_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "sales_invoice_line_batches_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_lines"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"sales_invoice_lines": {
                  Row: {
                    "base_qty": number,"batch_id": string | null,"company_id": string,"discount": number,"factor": number,"gross": number,"header_discount": number,"id": string,"invoice_id": string,"item_id": string,"item_unit_id": string,"line_no": number,"line_total": number,"list_price": number | null,"net": number,"qty": number,"tax_amount": number,"tax_id": string | null,"tax_inclusive": boolean | null,"tax_rate": number | null,"unit_price": number,"warehouse_id": string | null,"weight_from_barcode": boolean
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"batch_id"?: string | null,"company_id": string,"discount"?: number,"factor": number,"gross": number,"header_discount"?: number,"id"?: string,"invoice_id": string,"item_id": string,"item_unit_id": string,"line_no": number,"line_total": number,"list_price"?: number | null,"net": number,"qty": number,"tax_amount": number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_price": number,"warehouse_id"?: string | null,"weight_from_barcode"?: boolean
                  }
                  Update: {
                    "base_qty"?: number,"batch_id"?: string | null,"company_id"?: string,"discount"?: number,"factor"?: number,"gross"?: number,"header_discount"?: number,"id"?: string,"invoice_id"?: string,"item_id"?: string,"item_unit_id"?: string,"line_no"?: number,"line_total"?: number,"list_price"?: number | null,"net"?: number,"qty"?: number,"tax_amount"?: number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_price"?: number,"warehouse_id"?: string | null,"weight_from_barcode"?: boolean
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_invoice_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_invoice_lines_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_open"
      referencedColumns: ["company_id","invoice_id"]
    },{
      foreignKeyName: "sales_invoice_lines_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoice_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "sales_invoice_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoice_lines_company_id_item_id_item_unit_id_fkey"
      columns: ["company_id","item_id","item_unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "sales_invoice_lines_company_id_tax_id_fkey"
      columns: ["company_id","tax_id"]
isOneToOne: false
      referencedRelation: "taxes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoice_lines_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"sales_invoices": {
                  Row: {
                    "approved_by": string | null,"balance_due": number,"branch_id": string,"cancel_reason": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"cashier_member_id": string | null,"change_amount": number,"client_created_at": string | null,"client_request_id": string | null,"cogs_entry_id": string | null,"cogs_reversal_entry_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"customer_id": string,"customer_po_number": string | null,"delivery_mode": string,"discount_total": number,"draft_payments": Json | null,"due_date": string | null,"exchange_rate": number | null,"id": string,"invoice_date": string | null,"invoice_discount": number,"journal_entry_id": string | null,"notes": string | null,"number": string | null,"origin": string,"paid_amount": number,"party_snapshot": Json | null,"pos_shift_client_uuid": string | null,"posted_at": string | null,"posted_by": string | null,"price_list_id": string | null,"price_rate": number | null,"quote_id": string | null,"request_hash": string | null,"reversal_entry_id": string | null,"seller_snapshot": Json | null,"shift_id": string | null,"status": string,"subtotal": number,"tax_total": number,"terminal_id": string | null,"total": number,"total_base": number | null,"updated_at": string,"updated_by": string | null,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "approved_by"?: string | null,"balance_due"?: number,"branch_id": string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"cashier_member_id"?: string | null,"change_amount"?: number,"client_created_at"?: string | null,"client_request_id"?: string | null,"cogs_entry_id"?: string | null,"cogs_reversal_entry_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"customer_id": string,"customer_po_number"?: string | null,"delivery_mode"?: string,"discount_total"?: number,"draft_payments"?: Json | null,"due_date"?: string | null,"exchange_rate"?: number | null,"id"?: string,"invoice_date"?: string | null,"invoice_discount"?: number,"journal_entry_id"?: string | null,"notes"?: string | null,"number"?: string | null,"origin"?: string,"paid_amount"?: number,"party_snapshot"?: Json | null,"pos_shift_client_uuid"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"price_list_id"?: string | null,"price_rate"?: number | null,"quote_id"?: string | null,"request_hash"?: string | null,"reversal_entry_id"?: string | null,"seller_snapshot"?: Json | null,"shift_id"?: string | null,"status"?: string,"subtotal"?: number,"tax_total"?: number,"terminal_id"?: string | null,"total"?: number,"total_base"?: number | null,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id": string
                  }
                  Update: {
                    "approved_by"?: string | null,"balance_due"?: number,"branch_id"?: string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"cashier_member_id"?: string | null,"change_amount"?: number,"client_created_at"?: string | null,"client_request_id"?: string | null,"cogs_entry_id"?: string | null,"cogs_reversal_entry_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"customer_id"?: string,"customer_po_number"?: string | null,"delivery_mode"?: string,"discount_total"?: number,"draft_payments"?: Json | null,"due_date"?: string | null,"exchange_rate"?: number | null,"id"?: string,"invoice_date"?: string | null,"invoice_discount"?: number,"journal_entry_id"?: string | null,"notes"?: string | null,"number"?: string | null,"origin"?: string,"paid_amount"?: number,"party_snapshot"?: Json | null,"pos_shift_client_uuid"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"price_list_id"?: string | null,"price_rate"?: number | null,"quote_id"?: string | null,"request_hash"?: string | null,"reversal_entry_id"?: string | null,"seller_snapshot"?: Json | null,"shift_id"?: string | null,"status"?: string,"subtotal"?: number,"tax_total"?: number,"terminal_id"?: string | null,"total"?: number,"total_base"?: number | null,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_invoices_cashier_fk"
      columns: ["company_id","cashier_member_id"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_approved_by_fkey"
      columns: ["company_id","approved_by"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_cogs_entry_id_fkey"
      columns: ["company_id","cogs_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_cogs_reversal_entry_id_fkey"
      columns: ["company_id","cogs_reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_customer_id_fkey"
      columns: ["company_id","customer_id"]
isOneToOne: false
      referencedRelation: "customers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_invoices_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_price_list_id_fkey"
      columns: ["company_id","price_list_id"]
isOneToOne: false
      referencedRelation: "price_lists"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_quote_id_fkey"
      columns: ["company_id","quote_id"]
isOneToOne: false
      referencedRelation: "sales_quotes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_reversal_entry_id_fkey"
      columns: ["company_id","reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_shift_fk"
      columns: ["company_id","shift_id"]
isOneToOne: false
      referencedRelation: "pos_shifts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_terminal_fk"
      columns: ["company_id","terminal_id"]
isOneToOne: false
      referencedRelation: "pos_terminals"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"sales_line_reservation_costs": {
                  Row: {
                    "company_id": string,"cost_amount": number,"line_id": string,"reserved_value": number
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"cost_amount": number,"line_id": string,"reserved_value": number
                  }
                  Update: {
                    "company_id"?: string,"cost_amount"?: number,"line_id"?: string,"reserved_value"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_line_reservation_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_line_reservation_costs_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: false
      referencedRelation: "sales_line_reservations"
      referencedColumns: ["company_id","line_id"]
    }
                  ]
                },"sales_line_reservations": {
                  Row: {
                    "branch_id": string,"cancelled_qty": number,"company_id": string,"delivered_qty": number,"invoice_id": string,"item_id": string,"line_id": string,"reserved_qty": number | null,"sold_qty": number,"updated_at": string,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"cancelled_qty"?: number,"company_id": string,"delivered_qty"?: number,"invoice_id": string,"item_id": string,"line_id": string,"reserved_qty"?: never,"sold_qty": number,"updated_at"?: string,"warehouse_id": string
                  }
                  Update: {
                    "branch_id"?: string,"cancelled_qty"?: number,"company_id"?: string,"delivered_qty"?: number,"invoice_id"?: string,"item_id"?: string,"line_id"?: string,"reserved_qty"?: never,"sold_qty"?: number,"updated_at"?: string,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_line_reservations_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_line_reservations_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_line_reservations_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_open"
      referencedColumns: ["company_id","invoice_id"]
    },{
      foreignKeyName: "sales_line_reservations_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_line_reservations_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_line_reservations_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_line_reservations_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"sales_quote_lines": {
                  Row: {
                    "base_qty": number,"company_id": string,"discount": number,"factor": number,"gross": number,"header_discount": number,"id": string,"item_id": string,"item_unit_id": string,"line_no": number,"line_total": number,"list_price": number | null,"net": number,"qty": number,"quote_id": string,"tax_amount": number,"tax_id": string | null,"tax_inclusive": boolean | null,"tax_rate": number | null,"unit_price": number,"warehouse_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"company_id": string,"discount"?: number,"factor": number,"gross": number,"header_discount"?: number,"id"?: string,"item_id": string,"item_unit_id": string,"line_no": number,"line_total": number,"list_price"?: number | null,"net": number,"qty": number,"quote_id": string,"tax_amount": number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_price": number,"warehouse_id"?: string | null
                  }
                  Update: {
                    "base_qty"?: number,"company_id"?: string,"discount"?: number,"factor"?: number,"gross"?: number,"header_discount"?: number,"id"?: string,"item_id"?: string,"item_unit_id"?: string,"line_no"?: number,"line_total"?: number,"list_price"?: number | null,"net"?: number,"qty"?: number,"quote_id"?: string,"tax_amount"?: number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_price"?: number,"warehouse_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_quote_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_quote_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_quote_lines_company_id_item_id_item_unit_id_fkey"
      columns: ["company_id","item_id","item_unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "sales_quote_lines_company_id_quote_id_fkey"
      columns: ["company_id","quote_id"]
isOneToOne: false
      referencedRelation: "sales_quotes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_quote_lines_company_id_tax_id_fkey"
      columns: ["company_id","tax_id"]
isOneToOne: false
      referencedRelation: "taxes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_quote_lines_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"sales_quotes": {
                  Row: {
                    "branch_id": string,"client_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"customer_id": string,"customer_po_number": string | null,"discount_total": number,"id": string,"invoice_discount": number,"notes": string | null,"number": string,"party_snapshot": Json | null,"price_list_id": string | null,"price_rate": number | null,"quote_date": string,"request_hash": string | null,"seller_snapshot": Json | null,"status": string,"subtotal": number,"tax_total": number,"total": number,"updated_at": string,"updated_by": string | null,"valid_until": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"client_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"customer_id": string,"customer_po_number"?: string | null,"discount_total": number,"id"?: string,"invoice_discount"?: number,"notes"?: string | null,"number": string,"party_snapshot"?: Json | null,"price_list_id"?: string | null,"price_rate"?: number | null,"quote_date": string,"request_hash"?: string | null,"seller_snapshot"?: Json | null,"status"?: string,"subtotal": number,"tax_total": number,"total": number,"updated_at"?: string,"updated_by"?: string | null,"valid_until"?: string | null
                  }
                  Update: {
                    "branch_id"?: string,"client_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"customer_id"?: string,"customer_po_number"?: string | null,"discount_total"?: number,"id"?: string,"invoice_discount"?: number,"notes"?: string | null,"number"?: string,"party_snapshot"?: Json | null,"price_list_id"?: string | null,"price_rate"?: number | null,"quote_date"?: string,"request_hash"?: string | null,"seller_snapshot"?: Json | null,"status"?: string,"subtotal"?: number,"tax_total"?: number,"total"?: number,"updated_at"?: string,"updated_by"?: string | null,"valid_until"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_quotes_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_quotes_company_id_customer_id_fkey"
      columns: ["company_id","customer_id"]
isOneToOne: false
      referencedRelation: "customers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_quotes_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_quotes_company_id_price_list_id_fkey"
      columns: ["company_id","price_list_id"]
isOneToOne: false
      referencedRelation: "price_lists"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"sales_return_lines": {
                  Row: {
                    "base_qty": number,"batch_id": string | null,"company_id": string,"discount": number,"discount_net": number,"factor": number,"gross": number,"header_discount": number,"id": string,"item_id": string,"item_unit_id": string,"line_no": number,"line_total": number,"list_price": number | null,"net": number,"original_line_id": string | null,"qty": number,"return_id": string,"tax_amount": number,"tax_id": string | null,"tax_inclusive": boolean | null,"tax_rate": number | null,"unit_price": number,"warehouse_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"batch_id"?: string | null,"company_id": string,"discount"?: number,"discount_net"?: number,"factor": number,"gross": number,"header_discount"?: number,"id"?: string,"item_id": string,"item_unit_id": string,"line_no": number,"line_total": number,"list_price"?: number | null,"net": number,"original_line_id"?: string | null,"qty": number,"return_id": string,"tax_amount": number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_price": number,"warehouse_id"?: string | null
                  }
                  Update: {
                    "base_qty"?: number,"batch_id"?: string | null,"company_id"?: string,"discount"?: number,"discount_net"?: number,"factor"?: number,"gross"?: number,"header_discount"?: number,"id"?: string,"item_id"?: string,"item_unit_id"?: string,"line_no"?: number,"line_total"?: number,"list_price"?: number | null,"net"?: number,"original_line_id"?: string | null,"qty"?: number,"return_id"?: string,"tax_amount"?: number,"tax_id"?: string | null,"tax_inclusive"?: boolean | null,"tax_rate"?: number | null,"unit_price"?: number,"warehouse_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_return_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_return_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "sales_return_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_return_lines_company_id_item_id_item_unit_id_fkey"
      columns: ["company_id","item_id","item_unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "sales_return_lines_company_id_original_line_id_fkey"
      columns: ["company_id","original_line_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_return_lines_company_id_return_id_fkey"
      columns: ["company_id","return_id"]
isOneToOne: false
      referencedRelation: "sales_returns"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_return_lines_company_id_tax_id_fkey"
      columns: ["company_id","tax_id"]
isOneToOne: false
      referencedRelation: "taxes"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_return_lines_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"sales_returns": {
                  Row: {
                    "approved_by": string | null,"balance_credit": number,"branch_id": string,"cash_refund": number,"client_request_id": string,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"customer_id": string,"discount_total": number,"exchange_rate": number,"id": string,"invoice_discount": number,"journal_entry_id": string,"notes": string | null,"number": string,"original_invoice_id": string | null,"party_snapshot": Json | null,"price_list_id": string | null,"price_rate": number | null,"request_hash": string,"return_date": string,"seller_snapshot": Json | null,"status": string,"subtotal": number,"tax_total": number,"total": number,"total_base": number,"undelivered": boolean,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "approved_by"?: string | null,"balance_credit": number,"branch_id": string,"cash_refund": number,"client_request_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"customer_id": string,"discount_total": number,"exchange_rate": number,"id"?: string,"invoice_discount"?: number,"journal_entry_id": string,"notes"?: string | null,"number": string,"original_invoice_id"?: string | null,"party_snapshot"?: Json | null,"price_list_id"?: string | null,"price_rate"?: number | null,"request_hash": string,"return_date": string,"seller_snapshot"?: Json | null,"status"?: string,"subtotal": number,"tax_total": number,"total": number,"total_base": number,"undelivered"?: boolean,"warehouse_id": string
                  }
                  Update: {
                    "approved_by"?: string | null,"balance_credit"?: number,"branch_id"?: string,"cash_refund"?: number,"client_request_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"customer_id"?: string,"discount_total"?: number,"exchange_rate"?: number,"id"?: string,"invoice_discount"?: number,"journal_entry_id"?: string,"notes"?: string | null,"number"?: string,"original_invoice_id"?: string | null,"party_snapshot"?: Json | null,"price_list_id"?: string | null,"price_rate"?: number | null,"request_hash"?: string,"return_date"?: string,"seller_snapshot"?: Json | null,"status"?: string,"subtotal"?: number,"tax_total"?: number,"total"?: number,"total_base"?: number,"undelivered"?: boolean,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "sales_returns_company_id_approved_by_fkey"
      columns: ["company_id","approved_by"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_returns_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_returns_company_id_customer_id_fkey"
      columns: ["company_id","customer_id"]
isOneToOne: false
      referencedRelation: "customers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_returns_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sales_returns_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_returns_company_id_original_invoice_id_fkey"
      columns: ["company_id","original_invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_open"
      referencedColumns: ["company_id","invoice_id"]
    },{
      foreignKeyName: "sales_returns_company_id_original_invoice_id_fkey"
      columns: ["company_id","original_invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_returns_company_id_price_list_id_fkey"
      columns: ["company_id","price_list_id"]
isOneToOne: false
      referencedRelation: "price_lists"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_returns_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_adjustment_line_costs": {
                  Row: {
                    "adjustment_id": string,"company_id": string,"cost_amount": number,"id": string,"line_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "adjustment_id": string,"company_id": string,"cost_amount": number,"id"?: string,"line_id": string
                  }
                  Update: {
                    "adjustment_id"?: string,"company_id"?: string,"cost_amount"?: number,"id"?: string,"line_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_adjustment_line_costs_company_id_adjustment_id_fkey"
      columns: ["company_id","adjustment_id"]
isOneToOne: false
      referencedRelation: "stock_adjustments"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_adjustment_line_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_adjustment_line_costs_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: true
      referencedRelation: "stock_adjustment_lines"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_adjustment_lines": {
                  Row: {
                    "adjustment_id": string,"base_qty": number,"batch_id": string | null,"company_id": string,"factor": number,"id": string,"item_id": string,"line_no": number,"note": string | null,"qty": number,"reason": string,"unit_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "adjustment_id": string,"base_qty": number,"batch_id"?: string | null,"company_id": string,"factor": number,"id"?: string,"item_id": string,"line_no": number,"note"?: string | null,"qty": number,"reason": string,"unit_id": string
                  }
                  Update: {
                    "adjustment_id"?: string,"base_qty"?: number,"batch_id"?: string | null,"company_id"?: string,"factor"?: number,"id"?: string,"item_id"?: string,"line_no"?: number,"note"?: string | null,"qty"?: number,"reason"?: string,"unit_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_adjustment_lines_company_id_adjustment_id_fkey"
      columns: ["company_id","adjustment_id"]
isOneToOne: false
      referencedRelation: "stock_adjustments"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_adjustment_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_adjustment_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "stock_adjustment_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_adjustment_lines_company_id_item_id_unit_id_fkey"
      columns: ["company_id","item_id","unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","unit_id"]
    }
                  ]
                },"stock_adjustments": {
                  Row: {
                    "approved_by": string | null,"branch_id": string,"cancel_reason": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"client_request_id": string | null,"company_id": string,"content_hash": string | null,"created_at": string,"created_by": string | null,"doc_date": string | null,"id": string,"kind": string,"makers": (string)[],"note": string | null,"number": string,"post_request_id": string | null,"posted_at": string | null,"posted_by": string | null,"reason": string,"request_hash": string | null,"reverse_request_id": string | null,"reversed_by_id": string | null,"reverses_id": string | null,"self_approved": boolean,"status": string,"updated_at": string,"updated_by": string | null,"version": number,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "approved_by"?: string | null,"branch_id": string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id"?: string | null,"company_id": string,"content_hash"?: string | null,"created_at"?: string,"created_by"?: string | null,"doc_date"?: string | null,"id"?: string,"kind"?: string,"makers"?: (string)[],"note"?: string | null,"number": string,"post_request_id"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"reason": string,"request_hash"?: string | null,"reverse_request_id"?: string | null,"reversed_by_id"?: string | null,"reverses_id"?: string | null,"self_approved"?: boolean,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"version"?: number,"warehouse_id": string
                  }
                  Update: {
                    "approved_by"?: string | null,"branch_id"?: string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id"?: string | null,"company_id"?: string,"content_hash"?: string | null,"created_at"?: string,"created_by"?: string | null,"doc_date"?: string | null,"id"?: string,"kind"?: string,"makers"?: (string)[],"note"?: string | null,"number"?: string,"post_request_id"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"reason"?: string,"request_hash"?: string | null,"reverse_request_id"?: string | null,"reversed_by_id"?: string | null,"reverses_id"?: string | null,"self_approved"?: boolean,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"version"?: number,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_adjustments_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_adjustments_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_adjustments_company_id_reversed_by_id_fkey"
      columns: ["company_id","reversed_by_id"]
isOneToOne: false
      referencedRelation: "stock_adjustments"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_adjustments_company_id_reverses_id_fkey"
      columns: ["company_id","reverses_id"]
isOneToOne: false
      referencedRelation: "stock_adjustments"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_adjustments_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_balances": {
                  Row: {
                    "batch_id": string | null,"company_id": string,"id": string,"item_id": string,"qty": number,"updated_at": string,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "batch_id"?: string | null,"company_id": string,"id"?: string,"item_id": string,"qty"?: number,"updated_at"?: string,"warehouse_id": string
                  }
                  Update: {
                    "batch_id"?: string | null,"company_id"?: string,"id"?: string,"item_id"?: string,"qty"?: number,"updated_at"?: string,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_balances_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_balances_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "stock_balances_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_balances_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_count_lines": {
                  Row: {
                    "batch_id": string | null,"book_qty_at_start": number,"company_id": string,"count_id": string,"counted_at": string | null,"counted_by": string | null,"counted_qty": number | null,"diff_qty": number | null,"id": string,"item_id": string,"line_no": number,"moves_after_qty": number | null
                  }
                  ComputedFields: never
                  Insert: {
                    "batch_id"?: string | null,"book_qty_at_start": number,"company_id": string,"count_id": string,"counted_at"?: string | null,"counted_by"?: string | null,"counted_qty"?: number | null,"diff_qty"?: number | null,"id"?: string,"item_id": string,"line_no": number,"moves_after_qty"?: number | null
                  }
                  Update: {
                    "batch_id"?: string | null,"book_qty_at_start"?: number,"company_id"?: string,"count_id"?: string,"counted_at"?: string | null,"counted_by"?: string | null,"counted_qty"?: number | null,"diff_qty"?: number | null,"id"?: string,"item_id"?: string,"line_no"?: number,"moves_after_qty"?: number | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_count_lines_company_id_count_id_fkey"
      columns: ["company_id","count_id"]
isOneToOne: false
      referencedRelation: "stock_counts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_count_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_count_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "stock_count_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_count_open_items": {
                  Row: {
                    "company_id": string,"count_id": string,"item_id": string,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"count_id": string,"item_id": string,"warehouse_id": string
                  }
                  Update: {
                    "company_id"?: string,"count_id"?: string,"item_id"?: string,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_count_open_items_company_id_count_id_fkey"
      columns: ["company_id","count_id"]
isOneToOne: false
      referencedRelation: "stock_counts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_count_open_items_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_count_open_items_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_count_open_items_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_count_record_requests": {
                  Row: {
                    "company_id": string,"count_id": string,"created_at": string,"created_by": string | null,"id": string,"recorded": number,"request_hash": string,"request_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"count_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"recorded": number,"request_hash": string,"request_id": string
                  }
                  Update: {
                    "company_id"?: string,"count_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"recorded"?: number,"request_hash"?: string,"request_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_count_record_requests_company_id_count_id_fkey"
      columns: ["company_id","count_id"]
isOneToOne: false
      referencedRelation: "stock_counts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_count_record_requests_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"stock_counts": {
                  Row: {
                    "branch_id": string,"cancel_reason": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"client_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"note": string | null,"number": string,"posted_at": string | null,"posted_by": string | null,"request_hash": string | null,"scope": NonNullable<Json>,"started_at": string,"started_by": string | null,"status": string,"submitted_at": string | null,"submitted_by": string | null,"updated_at": string,"updated_by": string | null,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"note"?: string | null,"number": string,"posted_at"?: string | null,"posted_by"?: string | null,"request_hash"?: string | null,"scope": NonNullable<Json>,"started_at": string,"started_by"?: string | null,"status"?: string,"submitted_at"?: string | null,"submitted_by"?: string | null,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id": string
                  }
                  Update: {
                    "branch_id"?: string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"note"?: string | null,"number"?: string,"posted_at"?: string | null,"posted_by"?: string | null,"request_hash"?: string | null,"scope"?: NonNullable<Json>,"started_at"?: string,"started_by"?: string | null,"status"?: string,"submitted_at"?: string | null,"submitted_by"?: string | null,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_counts_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_counts_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_counts_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_move_costs": {
                  Row: {
                    "avg_cost_before": number | null,"company_id": string,"cost_amount": number,"cost_diff_amount": number,"covered_qty": number | null,"journal_entry_id": string | null,"last_cost_before": number | null,"move_id": string,"neg_qty": number | null,"reverses_move_id": string | null,"rounding_amount": number,"unit_cost_base": number
                  }
                  ComputedFields: never
                  Insert: {
                    "avg_cost_before"?: number | null,"company_id": string,"cost_amount"?: number,"cost_diff_amount"?: number,"covered_qty"?: number | null,"journal_entry_id"?: string | null,"last_cost_before"?: number | null,"move_id": string,"neg_qty"?: number | null,"reverses_move_id"?: string | null,"rounding_amount"?: number,"unit_cost_base": number
                  }
                  Update: {
                    "avg_cost_before"?: number | null,"company_id"?: string,"cost_amount"?: number,"cost_diff_amount"?: number,"covered_qty"?: number | null,"journal_entry_id"?: string | null,"last_cost_before"?: number | null,"move_id"?: string,"neg_qty"?: number | null,"reverses_move_id"?: string | null,"rounding_amount"?: number,"unit_cost_base"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_move_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_move_costs_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_move_costs_company_id_move_id_fkey"
      columns: ["company_id","move_id"]
isOneToOne: false
      referencedRelation: "stock_moves"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_move_costs_company_id_move_id_fkey"
      columns: ["company_id","move_id"]
isOneToOne: false
      referencedRelation: "v_stock_moves_costed"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_move_costs_company_id_reverses_move_id_fkey"
      columns: ["company_id","reverses_move_id"]
isOneToOne: false
      referencedRelation: "stock_moves"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_move_costs_company_id_reverses_move_id_fkey"
      columns: ["company_id","reverses_move_id"]
isOneToOne: false
      referencedRelation: "v_stock_moves_costed"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_moves": {
                  Row: {
                    "batch_id": string | null,"branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"item_id": string,"move_date": string,"move_type": string,"qty": number,"source_id": string,"source_line_id": string | null,"source_type": string,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "batch_id"?: string | null,"branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_id": string,"move_date": string,"move_type": string,"qty": number,"source_id": string,"source_line_id"?: string | null,"source_type": string,"warehouse_id": string
                  }
                  Update: {
                    "batch_id"?: string | null,"branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"item_id"?: string,"move_date"?: string,"move_type"?: string,"qty"?: number,"source_id"?: string,"source_line_id"?: string | null,"source_type"?: string,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_moves_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_moves_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_moves_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "stock_moves_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_moves_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_openings": {
                  Row: {
                    "branch_ids": (string)[],"client_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"entry_date": string,"id": string,"journal_entry_id": string | null,"row_count": number,"rows_hash": string,"status": string,"undo_entry_id": string | null,"undone_at": string | null,"undone_by": string | null,"undone_reason": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_ids": (string)[],"client_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"entry_date": string,"id"?: string,"journal_entry_id"?: string | null,"row_count": number,"rows_hash": string,"status"?: string,"undo_entry_id"?: string | null,"undone_at"?: string | null,"undone_by"?: string | null,"undone_reason"?: string | null
                  }
                  Update: {
                    "branch_ids"?: (string)[],"client_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"entry_date"?: string,"id"?: string,"journal_entry_id"?: string | null,"row_count"?: number,"rows_hash"?: string,"status"?: string,"undo_entry_id"?: string | null,"undone_at"?: string | null,"undone_by"?: string | null,"undone_reason"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_openings_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_openings_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_openings_company_id_undo_entry_id_fkey"
      columns: ["company_id","undo_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_reservation_move_costs": {
                  Row: {
                    "avg_cost_before": number | null,"company_id": string,"cost_amount": number,"cost_diff_amount": number,"covered_qty": number | null,"journal_entry_id": string | null,"last_cost_before": number | null,"move_id": string,"neg_qty": number | null,"reserved_value": number,"reverses_move_id": string | null,"rounding_amount": number,"unit_cost_base": number
                  }
                  ComputedFields: never
                  Insert: {
                    "avg_cost_before"?: number | null,"company_id": string,"cost_amount"?: number,"cost_diff_amount"?: number,"covered_qty"?: number | null,"journal_entry_id"?: string | null,"last_cost_before"?: number | null,"move_id": string,"neg_qty"?: number | null,"reserved_value": number,"reverses_move_id"?: string | null,"rounding_amount"?: number,"unit_cost_base"?: number
                  }
                  Update: {
                    "avg_cost_before"?: number | null,"company_id"?: string,"cost_amount"?: number,"cost_diff_amount"?: number,"covered_qty"?: number | null,"journal_entry_id"?: string | null,"last_cost_before"?: number | null,"move_id"?: string,"neg_qty"?: number | null,"reserved_value"?: number,"reverses_move_id"?: string | null,"rounding_amount"?: number,"unit_cost_base"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_reservation_move_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_reservation_move_costs_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_reservation_move_costs_company_id_move_id_fkey"
      columns: ["company_id","move_id"]
isOneToOne: false
      referencedRelation: "stock_reservation_moves"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_reservation_move_costs_company_id_reverses_move_id_fkey"
      columns: ["company_id","reverses_move_id"]
isOneToOne: false
      referencedRelation: "stock_reservation_moves"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_reservation_moves": {
                  Row: {
                    "branch_id": string,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"invoice_id": string,"item_id": string,"kind": string,"line_id": string,"move_date": string,"qty": number,"source_id": string,"source_line_id": string | null,"source_type": string,"stock_move_id": string | null,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"invoice_id": string,"item_id": string,"kind": string,"line_id": string,"move_date": string,"qty": number,"source_id": string,"source_line_id"?: string | null,"source_type": string,"stock_move_id"?: string | null,"warehouse_id": string
                  }
                  Update: {
                    "branch_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"invoice_id"?: string,"item_id"?: string,"kind"?: string,"line_id"?: string,"move_date"?: string,"qty"?: number,"source_id"?: string,"source_line_id"?: string | null,"source_type"?: string,"stock_move_id"?: string | null,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_reservation_moves_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_reservation_moves_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_reservation_moves_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_open"
      referencedColumns: ["company_id","invoice_id"]
    },{
      foreignKeyName: "stock_reservation_moves_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_reservation_moves_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_reservation_moves_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: false
      referencedRelation: "sales_line_reservations"
      referencedColumns: ["company_id","line_id"]
    },{
      foreignKeyName: "stock_reservation_moves_company_id_stock_move_id_fkey"
      columns: ["company_id","stock_move_id"]
isOneToOne: false
      referencedRelation: "stock_moves"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_reservation_moves_company_id_stock_move_id_fkey"
      columns: ["company_id","stock_move_id"]
isOneToOne: false
      referencedRelation: "v_stock_moves_costed"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_reservation_moves_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_reserved": {
                  Row: {
                    "company_id": string,"item_id": string,"qty": number,"updated_at": string,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"item_id": string,"qty"?: number,"updated_at"?: string,"warehouse_id": string
                  }
                  Update: {
                    "company_id"?: string,"item_id"?: string,"qty"?: number,"updated_at"?: string,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_reserved_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_reserved_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_reserved_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_transfer_line_costs": {
                  Row: {
                    "company_id": string,"cost_amount": number,"id": string,"line_id": string,"transfer_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"cost_amount": number,"id"?: string,"line_id": string,"transfer_id": string
                  }
                  Update: {
                    "company_id"?: string,"cost_amount"?: number,"id"?: string,"line_id"?: string,"transfer_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_transfer_line_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_transfer_line_costs_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: true
      referencedRelation: "stock_transfer_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_transfer_line_costs_company_id_transfer_id_fkey"
      columns: ["company_id","transfer_id"]
isOneToOne: false
      referencedRelation: "stock_transfers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_transfer_lines": {
                  Row: {
                    "base_qty": number,"batch_id": string | null,"company_id": string,"factor": number,"id": string,"item_id": string,"line_no": number,"note": string | null,"qty": number,"qty_received": number | null,"receive_note": string | null,"received_base_qty": number | null,"transfer_id": string,"unit_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"batch_id"?: string | null,"company_id": string,"factor": number,"id"?: string,"item_id": string,"line_no": number,"note"?: string | null,"qty": number,"qty_received"?: number | null,"receive_note"?: string | null,"received_base_qty"?: number | null,"transfer_id": string,"unit_id": string
                  }
                  Update: {
                    "base_qty"?: number,"batch_id"?: string | null,"company_id"?: string,"factor"?: number,"id"?: string,"item_id"?: string,"line_no"?: number,"note"?: string | null,"qty"?: number,"qty_received"?: number | null,"receive_note"?: string | null,"received_base_qty"?: number | null,"transfer_id"?: string,"unit_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_transfer_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_transfer_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "stock_transfer_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_transfer_lines_company_id_item_id_unit_id_fkey"
      columns: ["company_id","item_id","unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","unit_id"]
    },{
      foreignKeyName: "stock_transfer_lines_company_id_transfer_id_fkey"
      columns: ["company_id","transfer_id"]
isOneToOne: false
      referencedRelation: "stock_transfers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_transfers": {
                  Row: {
                    "auto_receive": boolean,"cancel_reason": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"client_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"dest_branch_id": string,"dest_warehouse_id": string,"doc_date": string | null,"id": string,"note": string | null,"number": string,"receive_date": string | null,"receive_hash": string | null,"receive_request_id": string | null,"received_at": string | null,"received_by": string | null,"request_hash": string | null,"sent_at": string | null,"sent_by": string | null,"shortage_approved_by": string | null,"source_branch_id": string,"source_warehouse_id": string,"status": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "auto_receive": boolean,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"dest_branch_id": string,"dest_warehouse_id": string,"doc_date"?: string | null,"id"?: string,"note"?: string | null,"number": string,"receive_date"?: string | null,"receive_hash"?: string | null,"receive_request_id"?: string | null,"received_at"?: string | null,"received_by"?: string | null,"request_hash"?: string | null,"sent_at"?: string | null,"sent_by"?: string | null,"shortage_approved_by"?: string | null,"source_branch_id": string,"source_warehouse_id": string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "auto_receive"?: boolean,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"dest_branch_id"?: string,"dest_warehouse_id"?: string,"doc_date"?: string | null,"id"?: string,"note"?: string | null,"number"?: string,"receive_date"?: string | null,"receive_hash"?: string | null,"receive_request_id"?: string | null,"received_at"?: string | null,"received_by"?: string | null,"request_hash"?: string | null,"sent_at"?: string | null,"sent_by"?: string | null,"shortage_approved_by"?: string | null,"source_branch_id"?: string,"source_warehouse_id"?: string,"status"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_transfers_company_id_dest_branch_id_fkey"
      columns: ["company_id","dest_branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_transfers_company_id_dest_warehouse_id_fkey"
      columns: ["company_id","dest_warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_transfers_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_transfers_company_id_shortage_approved_by_fkey"
      columns: ["company_id","shortage_approved_by"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_transfers_company_id_source_branch_id_fkey"
      columns: ["company_id","source_branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_transfers_company_id_source_warehouse_id_fkey"
      columns: ["company_id","source_warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_voucher_line_costs": {
                  Row: {
                    "company_id": string,"cost_amount": number | null,"id": string,"line_id": string,"unit_cost_base": number | null,"voucher_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "company_id": string,"cost_amount"?: number | null,"id"?: string,"line_id": string,"unit_cost_base"?: number | null,"voucher_id": string
                  }
                  Update: {
                    "company_id"?: string,"cost_amount"?: number | null,"id"?: string,"line_id"?: string,"unit_cost_base"?: number | null,"voucher_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_voucher_line_costs_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_voucher_line_costs_company_id_line_id_fkey"
      columns: ["company_id","line_id"]
isOneToOne: true
      referencedRelation: "stock_voucher_lines"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_voucher_line_costs_company_id_voucher_id_fkey"
      columns: ["company_id","voucher_id"]
isOneToOne: false
      referencedRelation: "stock_vouchers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_voucher_lines": {
                  Row: {
                    "base_qty": number,"batch_id": string | null,"batch_no": string | null,"company_id": string,"expiry_date": string | null,"factor": number,"id": string,"item_id": string,"line_no": number,"note": string | null,"qty": number,"unit_id": string,"voucher_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "base_qty": number,"batch_id"?: string | null,"batch_no"?: string | null,"company_id": string,"expiry_date"?: string | null,"factor": number,"id"?: string,"item_id": string,"line_no": number,"note"?: string | null,"qty": number,"unit_id": string,"voucher_id": string
                  }
                  Update: {
                    "base_qty"?: number,"batch_id"?: string | null,"batch_no"?: string | null,"company_id"?: string,"expiry_date"?: string | null,"factor"?: number,"id"?: string,"item_id"?: string,"line_no"?: number,"note"?: string | null,"qty"?: number,"unit_id"?: string,"voucher_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_voucher_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_voucher_lines_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "stock_voucher_lines_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_voucher_lines_company_id_item_id_unit_id_fkey"
      columns: ["company_id","item_id","unit_id"]
isOneToOne: false
      referencedRelation: "item_units"
      referencedColumns: ["company_id","item_id","unit_id"]
    },{
      foreignKeyName: "stock_voucher_lines_company_id_voucher_id_fkey"
      columns: ["company_id","voucher_id"]
isOneToOne: false
      referencedRelation: "stock_vouchers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"stock_voucher_reasons": {
                  Row: {
                    "account_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"direction": string,"id": string,"is_active": boolean,"name_ar": string,"name_en": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "account_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"direction": string,"id"?: string,"is_active"?: boolean,"name_ar": string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "account_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"direction"?: string,"id"?: string,"is_active"?: boolean,"name_ar"?: string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_voucher_reasons_company_id_account_id_fkey"
      columns: ["company_id","account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_voucher_reasons_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"stock_vouchers": {
                  Row: {
                    "branch_id": string,"cancel_reason": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"client_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"direction": string,"doc_date": string | null,"id": string,"note": string | null,"number": string,"post_request_id": string | null,"posted_at": string | null,"posted_by": string | null,"reason_id": string,"request_hash": string | null,"status": string,"updated_at": string,"updated_by": string | null,"warehouse_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"direction": string,"doc_date"?: string | null,"id"?: string,"note"?: string | null,"number": string,"post_request_id"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"reason_id": string,"request_hash"?: string | null,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id": string
                  }
                  Update: {
                    "branch_id"?: string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"client_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"direction"?: string,"doc_date"?: string | null,"id"?: string,"note"?: string | null,"number"?: string,"post_request_id"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"reason_id"?: string,"request_hash"?: string | null,"status"?: string,"updated_at"?: string,"updated_by"?: string | null,"warehouse_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "stock_vouchers_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_vouchers_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_vouchers_company_id_reason_id_fkey"
      columns: ["company_id","reason_id"]
isOneToOne: false
      referencedRelation: "stock_voucher_reasons"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_vouchers_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"subscription_events": {
                  Row: {
                    "amount": number | null,"company_id": string,"created_at": string,"created_by": string | null,"event": string,"id": string,"payment_note": string | null,"period_end": string | null,"period_start": string | null,"plan_code": string | null,"request_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "amount"?: number | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"event": string,"id"?: string,"payment_note"?: string | null,"period_end"?: string | null,"period_start"?: string | null,"plan_code"?: string | null,"request_id"?: string | null
                  }
                  Update: {
                    "amount"?: number | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"event"?: string,"id"?: string,"payment_note"?: string | null,"period_end"?: string | null,"period_start"?: string | null,"plan_code"?: string | null,"request_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "subscription_events_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "subscription_events_plan_code_fkey"
      columns: ["plan_code"]
isOneToOne: false
      referencedRelation: "plans"
      referencedColumns: ["code"]
    },{
      foreignKeyName: "subscription_events_request_id_fkey"
      columns: ["request_id"]
isOneToOne: false
      referencedRelation: "subscription_requests"
      referencedColumns: ["id"]
    }
                  ]
                },"subscription_requests": {
                  Row: {
                    "admin_note": string | null,"amount_paid": number,"approved_quote": Json | null,"base_request_id": string | null,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"decided_at": string | null,"decided_by": string | null,"extra_branch_price": number,"extra_branches": number,"extra_user_price": number,"extra_users": number,"id": string,"max_branches": number,"max_terminals": number | null,"max_users": number | null,"mode": string,"number": string,"payment_method_id": string | null,"payment_method_name": string | null,"period": string,"period_end": string | null,"period_price": number,"period_start": string | null,"plan_code": string,"plan_price": number,"quote": NonNullable<Json>,"receipt_number": string | null,"receipt_path": string | null,"reject_reason": string | null,"request_id": string,"status": string,"total": number,"transaction_no": string | null,"transfer_date": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "admin_note"?: string | null,"amount_paid"?: number,"approved_quote"?: Json | null,"base_request_id"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"decided_at"?: string | null,"decided_by"?: string | null,"extra_branch_price"?: number,"extra_branches"?: number,"extra_user_price"?: number,"extra_users"?: number,"id"?: string,"max_branches": number,"max_terminals"?: number | null,"max_users"?: number | null,"mode"?: string,"number": string,"payment_method_id"?: string | null,"payment_method_name"?: string | null,"period": string,"period_end"?: string | null,"period_price": number,"period_start"?: string | null,"plan_code": string,"plan_price": number,"quote"?: NonNullable<Json>,"receipt_number"?: string | null,"receipt_path"?: string | null,"reject_reason"?: string | null,"request_id": string,"status"?: string,"total": number,"transaction_no"?: string | null,"transfer_date"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "admin_note"?: string | null,"amount_paid"?: number,"approved_quote"?: Json | null,"base_request_id"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"decided_at"?: string | null,"decided_by"?: string | null,"extra_branch_price"?: number,"extra_branches"?: number,"extra_user_price"?: number,"extra_users"?: number,"id"?: string,"max_branches"?: number,"max_terminals"?: number | null,"max_users"?: number | null,"mode"?: string,"number"?: string,"payment_method_id"?: string | null,"payment_method_name"?: string | null,"period"?: string,"period_end"?: string | null,"period_price"?: number,"period_start"?: string | null,"plan_code"?: string,"plan_price"?: number,"quote"?: NonNullable<Json>,"receipt_number"?: string | null,"receipt_path"?: string | null,"reject_reason"?: string | null,"request_id"?: string,"status"?: string,"total"?: number,"transaction_no"?: string | null,"transfer_date"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "subscription_requests_base_request_id_fkey"
      columns: ["base_request_id"]
isOneToOne: false
      referencedRelation: "subscription_requests"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "subscription_requests_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "subscription_requests_plan_code_fkey"
      columns: ["plan_code"]
isOneToOne: false
      referencedRelation: "plans"
      referencedColumns: ["code"]
    }
                  ]
                },"supplier_bank": {
                  Row: {
                    "bank_account_no": string | null,"bank_changed_at": string,"bank_changed_by": string | null,"bank_first_entry": boolean,"bank_name": string | null,"company_id": string,"created_at": string,"created_by": string | null,"iban": string | null,"id": string,"supplier_id": string,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "bank_account_no"?: string | null,"bank_changed_at"?: string,"bank_changed_by"?: string | null,"bank_first_entry"?: boolean,"bank_name"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"iban"?: string | null,"id"?: string,"supplier_id": string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "bank_account_no"?: string | null,"bank_changed_at"?: string,"bank_changed_by"?: string | null,"bank_first_entry"?: boolean,"bank_name"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"iban"?: string | null,"id"?: string,"supplier_id"?: string,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "supplier_bank_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "supplier_bank_company_id_supplier_id_fkey"
      columns: ["company_id","supplier_id"]
isOneToOne: true
      referencedRelation: "suppliers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"supplier_opening_lines": {
                  Row: {
                    "amount": number,"company_id": string,"due_date": string | null,"line_no": number,"opening_id": string,"reference": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"company_id": string,"due_date"?: string | null,"line_no": number,"opening_id": string,"reference"?: string | null
                  }
                  Update: {
                    "amount"?: number,"company_id"?: string,"due_date"?: string | null,"line_no"?: number,"opening_id"?: string,"reference"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "supplier_opening_lines_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "supplier_opening_lines_company_id_opening_id_fkey"
      columns: ["company_id","opening_id"]
isOneToOne: false
      referencedRelation: "supplier_openings"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"supplier_openings": {
                  Row: {
                    "amount": number,"amount_base": number,"branch_id": string,"client_request_id": string,"company_id": string,"created_at": string,"created_by": string | null,"currency": string,"entry_date": string,"exchange_rate": number,"id": string,"journal_entry_id": string,"line_count": number,"request_hash": string,"status": string,"supplier_id": string,"undo_entry_id": string | null,"undone_at": string | null,"undone_by": string | null,"undone_reason": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"amount_base": number,"branch_id": string,"client_request_id": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"currency": string,"entry_date": string,"exchange_rate": number,"id"?: string,"journal_entry_id": string,"line_count": number,"request_hash": string,"status"?: string,"supplier_id": string,"undo_entry_id"?: string | null,"undone_at"?: string | null,"undone_by"?: string | null,"undone_reason"?: string | null
                  }
                  Update: {
                    "amount"?: number,"amount_base"?: number,"branch_id"?: string,"client_request_id"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"entry_date"?: string,"exchange_rate"?: number,"id"?: string,"journal_entry_id"?: string,"line_count"?: number,"request_hash"?: string,"status"?: string,"supplier_id"?: string,"undo_entry_id"?: string | null,"undone_at"?: string | null,"undone_by"?: string | null,"undone_reason"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "supplier_openings_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "supplier_openings_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "supplier_openings_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "supplier_openings_company_id_supplier_id_fkey"
      columns: ["company_id","supplier_id"]
isOneToOne: false
      referencedRelation: "suppliers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "supplier_openings_company_id_undo_entry_id_fkey"
      columns: ["company_id","undo_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"suppliers": {
                  Row: {
                    "address": string | null,"category_id": string | null,"code": string,"commercial_registration": string | null,"company_id": string,"contact_name": string | null,"country": string | null,"created_at": string,"created_by": string | null,"credit_limit": number | null,"currency": string,"email": string | null,"id": string,"is_active": boolean,"name": string,"notes": string | null,"payment_terms_days": number | null,"phone": string | null,"supplier_kind": string | null,"tax_number": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "address"?: string | null,"category_id"?: string | null,"code": string,"commercial_registration"?: string | null,"company_id": string,"contact_name"?: string | null,"country"?: string | null,"created_at"?: string,"created_by"?: string | null,"credit_limit"?: number | null,"currency"?: string,"email"?: string | null,"id"?: string,"is_active"?: boolean,"name": string,"notes"?: string | null,"payment_terms_days"?: number | null,"phone"?: string | null,"supplier_kind"?: string | null,"tax_number"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "address"?: string | null,"category_id"?: string | null,"code"?: string,"commercial_registration"?: string | null,"company_id"?: string,"contact_name"?: string | null,"country"?: string | null,"created_at"?: string,"created_by"?: string | null,"credit_limit"?: number | null,"currency"?: string,"email"?: string | null,"id"?: string,"is_active"?: boolean,"name"?: string,"notes"?: string | null,"payment_terms_days"?: number | null,"phone"?: string | null,"supplier_kind"?: string | null,"tax_number"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "suppliers_category_fk"
      columns: ["company_id","category_id"]
isOneToOne: false
      referencedRelation: "party_categories"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "suppliers_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"sync_batches": {
                  Row: {
                    "branch_id": string,"company_id": string,"documents": number,"duplicates": number,"id": string,"member_id": string,"posted": number,"received_at": string,"rejected": number,"terminal_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "branch_id": string,"company_id": string,"documents"?: number,"duplicates"?: number,"id"?: string,"member_id": string,"posted"?: number,"received_at"?: string,"rejected"?: number,"terminal_id": string
                  }
                  Update: {
                    "branch_id"?: string,"company_id"?: string,"documents"?: number,"duplicates"?: number,"id"?: string,"member_id"?: string,"posted"?: number,"received_at"?: string,"rejected"?: number,"terminal_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "sync_batches_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sync_batches_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sync_batches_company_id_member_id_fkey"
      columns: ["company_id","member_id"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sync_batches_company_id_terminal_id_fkey"
      columns: ["company_id","terminal_id"]
isOneToOne: false
      referencedRelation: "pos_terminals"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"sync_issues": {
                  Row: {
                    "batch_id": string | null,"branch_id": string,"client_uuid": string,"company_id": string,"created_at": string,"device_payload": NonNullable<Json>,"doc_type": string,"error_code": string,"error_detail": Json | null,"id": string,"invoice_id": string | null,"kind": string,"payload": NonNullable<Json>,"resolution": string | null,"resolution_note": string | null,"resolved_at": string | null,"resolved_by_member_id": string | null,"status": string,"terminal_id": string,"uploader_member_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "batch_id"?: string | null,"branch_id": string,"client_uuid": string,"company_id": string,"created_at"?: string,"device_payload": NonNullable<Json>,"doc_type": string,"error_code": string,"error_detail"?: Json | null,"id"?: string,"invoice_id"?: string | null,"kind": string,"payload": NonNullable<Json>,"resolution"?: string | null,"resolution_note"?: string | null,"resolved_at"?: string | null,"resolved_by_member_id"?: string | null,"status"?: string,"terminal_id": string,"uploader_member_id": string
                  }
                  Update: {
                    "batch_id"?: string | null,"branch_id"?: string,"client_uuid"?: string,"company_id"?: string,"created_at"?: string,"device_payload"?: NonNullable<Json>,"doc_type"?: string,"error_code"?: string,"error_detail"?: Json | null,"id"?: string,"invoice_id"?: string | null,"kind"?: string,"payload"?: NonNullable<Json>,"resolution"?: string | null,"resolution_note"?: string | null,"resolved_at"?: string | null,"resolved_by_member_id"?: string | null,"status"?: string,"terminal_id"?: string,"uploader_member_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "sync_issues_company_id_batch_id_fkey"
      columns: ["company_id","batch_id"]
isOneToOne: false
      referencedRelation: "sync_batches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sync_issues_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sync_issues_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "sync_issues_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoice_open"
      referencedColumns: ["company_id","invoice_id"]
    },{
      foreignKeyName: "sync_issues_company_id_invoice_id_fkey"
      columns: ["company_id","invoice_id"]
isOneToOne: false
      referencedRelation: "sales_invoices"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sync_issues_company_id_resolved_by_member_id_fkey"
      columns: ["company_id","resolved_by_member_id"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sync_issues_company_id_terminal_id_fkey"
      columns: ["company_id","terminal_id"]
isOneToOne: false
      referencedRelation: "pos_terminals"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sync_issues_company_id_uploader_member_id_fkey"
      columns: ["company_id","uploader_member_id"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"taxes": {
                  Row: {
                    "account_in": string | null,"account_out": string | null,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"is_active": boolean,"is_inclusive": boolean,"kind": string,"kind_corrected_at": string | null,"kind_corrected_by": string | null,"name_ar": string,"rate": number,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "account_in"?: string | null,"account_out"?: string | null,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"is_inclusive"?: boolean,"kind"?: string,"kind_corrected_at"?: string | null,"kind_corrected_by"?: string | null,"name_ar": string,"rate": number,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "account_in"?: string | null,"account_out"?: string | null,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"is_inclusive"?: boolean,"kind"?: string,"kind_corrected_at"?: string | null,"kind_corrected_by"?: string | null,"name_ar"?: string,"rate"?: number,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "taxes_company_id_account_in_fkey"
      columns: ["company_id","account_in"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "taxes_company_id_account_out_fkey"
      columns: ["company_id","account_out"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "taxes_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "taxes_kind_corrected_by_fkey"
      columns: ["company_id","kind_corrected_by"]
isOneToOne: false
      referencedRelation: "company_members"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"units": {
                  Row: {
                    "allows_fractions": boolean,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"is_active": boolean,"name_ar": string,"name_en": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "allows_fractions"?: boolean,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar": string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "allows_fractions"?: boolean,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"name_ar"?: string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "units_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"voucher_allocations": {
                  Row: {
                    "amount": number,"amount_base": number,"branch_id": string,"company_id": string,"created_at": string,"currency": string,"document_id": string,"document_type": string,"fx_diff_base": number,"id": string,"rate_doc": number,"rate_pay": number,"voucher_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"amount_base": number,"branch_id": string,"company_id": string,"created_at"?: string,"currency": string,"document_id": string,"document_type": string,"fx_diff_base"?: number,"id"?: string,"rate_doc": number,"rate_pay": number,"voucher_id": string
                  }
                  Update: {
                    "amount"?: number,"amount_base"?: number,"branch_id"?: string,"company_id"?: string,"created_at"?: string,"currency"?: string,"document_id"?: string,"document_type"?: string,"fx_diff_base"?: number,"id"?: string,"rate_doc"?: number,"rate_pay"?: number,"voucher_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "voucher_allocations_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "voucher_allocations_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "voucher_allocations_company_id_voucher_id_fkey"
      columns: ["company_id","voucher_id"]
isOneToOne: false
      referencedRelation: "vouchers"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"vouchers": {
                  Row: {
                    "amount": number,"amount_base": number | null,"attachment_path": string | null,"branch_id": string,"cancel_reason": string | null,"cancelled_at": string | null,"cancelled_by": string | null,"cash_account_id": string,"client_request_id": string | null,"company_id": string,"counter_account_id": string | null,"counterparty_name": string | null,"created_at": string,"created_by": string | null,"currency": string,"discount_amount": number,"draft_allocations": Json | null,"exchange_rate": number | null,"id": string,"journal_entry_id": string | null,"notes": string | null,"number": string | null,"party_id": string | null,"party_snapshot": Json | null,"party_type": string | null,"posted_at": string | null,"posted_by": string | null,"reference": string | null,"request_hash": string | null,"reversal_entry_id": string | null,"seller_snapshot": Json | null,"status": string,"to_cash_account_id": string | null,"type": string,"updated_at": string,"updated_by": string | null,"voucher_date": string
                  }
                  ComputedFields: never
                  Insert: {
                    "amount": number,"amount_base"?: number | null,"attachment_path"?: string | null,"branch_id": string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"cash_account_id": string,"client_request_id"?: string | null,"company_id": string,"counter_account_id"?: string | null,"counterparty_name"?: string | null,"created_at"?: string,"created_by"?: string | null,"currency": string,"discount_amount"?: number,"draft_allocations"?: Json | null,"exchange_rate"?: number | null,"id"?: string,"journal_entry_id"?: string | null,"notes"?: string | null,"number"?: string | null,"party_id"?: string | null,"party_snapshot"?: Json | null,"party_type"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"reference"?: string | null,"request_hash"?: string | null,"reversal_entry_id"?: string | null,"seller_snapshot"?: Json | null,"status"?: string,"to_cash_account_id"?: string | null,"type": string,"updated_at"?: string,"updated_by"?: string | null,"voucher_date": string
                  }
                  Update: {
                    "amount"?: number,"amount_base"?: number | null,"attachment_path"?: string | null,"branch_id"?: string,"cancel_reason"?: string | null,"cancelled_at"?: string | null,"cancelled_by"?: string | null,"cash_account_id"?: string,"client_request_id"?: string | null,"company_id"?: string,"counter_account_id"?: string | null,"counterparty_name"?: string | null,"created_at"?: string,"created_by"?: string | null,"currency"?: string,"discount_amount"?: number,"draft_allocations"?: Json | null,"exchange_rate"?: number | null,"id"?: string,"journal_entry_id"?: string | null,"notes"?: string | null,"number"?: string | null,"party_id"?: string | null,"party_snapshot"?: Json | null,"party_type"?: string | null,"posted_at"?: string | null,"posted_by"?: string | null,"reference"?: string | null,"request_hash"?: string | null,"reversal_entry_id"?: string | null,"seller_snapshot"?: Json | null,"status"?: string,"to_cash_account_id"?: string | null,"type"?: string,"updated_at"?: string,"updated_by"?: string | null,"voucher_date"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "vouchers_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "vouchers_company_id_cash_account_id_fkey"
      columns: ["company_id","cash_account_id"]
isOneToOne: false
      referencedRelation: "cash_accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "vouchers_company_id_counter_account_id_fkey"
      columns: ["company_id","counter_account_id"]
isOneToOne: false
      referencedRelation: "accounts"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "vouchers_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "vouchers_company_id_journal_entry_id_fkey"
      columns: ["company_id","journal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "vouchers_company_id_reversal_entry_id_fkey"
      columns: ["company_id","reversal_entry_id"]
isOneToOne: false
      referencedRelation: "journal_entries"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "vouchers_company_id_to_cash_account_id_fkey"
      columns: ["company_id","to_cash_account_id"]
isOneToOne: false
      referencedRelation: "cash_accounts"
      referencedColumns: ["company_id","id"]
    }
                  ]
                },"warehouses": {
                  Row: {
                    "address": string | null,"branch_id": string | null,"code": string,"company_id": string,"created_at": string,"created_by": string | null,"id": string,"is_active": boolean,"is_default_sales": boolean,"kind": string,"name_ar": string,"name_en": string | null,"updated_at": string,"updated_by": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "address"?: string | null,"branch_id"?: string | null,"code": string,"company_id": string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"is_default_sales"?: boolean,"kind"?: string,"name_ar": string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Update: {
                    "address"?: string | null,"branch_id"?: string | null,"code"?: string,"company_id"?: string,"created_at"?: string,"created_by"?: string | null,"id"?: string,"is_active"?: boolean,"is_default_sales"?: boolean,"kind"?: string,"name_ar"?: string,"name_en"?: string | null,"updated_at"?: string,"updated_by"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "warehouses_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "warehouses_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                }
          }
          Views: {
            "sales_invoice_open": {
                  Row: {
                    "allocated": number | null,"balance_due": number,"branch_id": string,"company_id": string,"currency": string,"customer_id": string,"due_date": string | null,"invoice_date": string | null,"invoice_id": string,"number": string | null,"open_amount": number | null,"status": string
                  }
                  ComputedFields: never
                  Relationships: [
                    {
      foreignKeyName: "sales_invoices_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_customer_id_fkey"
      columns: ["company_id","customer_id"]
isOneToOne: false
      referencedRelation: "customers"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "sales_invoices_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    }
                  ]
                },"v_stock_moves_costed": {
                  Row: {
                    "batch_id": string | null,"branch_id": string,"company_id": string,"cost_amount": number,"cost_diff_amount": number,"id": string,"item_id": string,"journal_entry_id": string | null,"move_date": string,"move_type": string,"qty": number,"rounding_amount": number,"source_id": string,"source_line_id": string | null,"source_type": string,"unit_cost_base": number,"warehouse_id": string
                  }
                  ComputedFields: never
                  Relationships: [
                    {
      foreignKeyName: "stock_moves_company_id_branch_id_fkey"
      columns: ["company_id","branch_id"]
isOneToOne: false
      referencedRelation: "branches"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_moves_company_id_fkey"
      columns: ["company_id"]
isOneToOne: false
      referencedRelation: "companies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "stock_moves_company_id_item_id_batch_id_fkey"
      columns: ["company_id","item_id","batch_id"]
isOneToOne: false
      referencedRelation: "batches"
      referencedColumns: ["company_id","item_id","id"]
    },{
      foreignKeyName: "stock_moves_company_id_item_id_fkey"
      columns: ["company_id","item_id"]
isOneToOne: false
      referencedRelation: "items"
      referencedColumns: ["company_id","id"]
    },{
      foreignKeyName: "stock_moves_company_id_warehouse_id_fkey"
      columns: ["company_id","warehouse_id"]
isOneToOne: false
      referencedRelation: "warehouses"
      referencedColumns: ["company_id","id"]
    }
                  ]
                }
          }
          Functions: {
            "account_deactivate":
{ Args: { "p_account_id": string,"p_company_id": string }; Returns: Json
                           },
"account_mapping_set":
{ Args: { "p_account_id": string,"p_branch_id"?: string,"p_company_id": string,"p_key": string }; Returns: Json
                           },
"account_upsert":
{ Args: { "p_account": Json,"p_company_id": string }; Returns: Json
                           },
"admin_billing_overview":
{ Args: Record<PropertyKey, never>; Returns: Json
                           },
"admin_company_list":
{ Args: { "p_filters"?: Json }; Returns: Json
                           },
"admin_company_suspend":
{ Args: { "p_company_id": string,"p_reason": string }; Returns: Json
                           },
"admin_member_clear_pins":
{ Args: { "p_company_id": string,"p_member_id": string,"p_reason": string }; Returns: Json
                           },
"admin_member_find":
{ Args: { "p_company_id": string,"p_query": string }; Returns: Json
                           },
"admin_payment_method_upsert":
{ Args: { "p_method": Json }; Returns: Json
                           },
"admin_plan_upsert":
{ Args: { "p_plan": Json }; Returns: Json
                           },
"admin_platform_settings_set":
{ Args: { "p_settings": Json }; Returns: Json
                           },
"admin_subscription_activate":
{ Args: { "p_company_id": string,"p_months": number,"p_payment_note": string,"p_plan_code": string }; Returns: Json
                           },
"admin_subscription_extend":
{ Args: { "p_company_id": string,"p_months": number,"p_payment_note": string }; Returns: Json
                           },
"admin_subscription_extend_v2":
{ Args: { "p_company_id": string,"p_extension": Json }; Returns: Json
                           },
"admin_subscription_request_approve":
{ Args: { "p_note": string,"p_request_id": string }; Returns: Json
                           },
"admin_subscription_request_reject":
{ Args: { "p_reason": string,"p_request_id": string }; Returns: Json
                           },
"admin_subscription_requests":
{ Args: { "p_filters"?: Json }; Returns: Json
                           },
"advance_cancel":
{ Args: { "p_advance_id": string,"p_company_id": string,"p_reason": string }; Returns: Json
                           },
"advance_create":
{ Args: { "p_advance": Json,"p_company_id": string }; Returns: Json
                           },
"advance_installment_postpone":
{ Args: { "p_company_id": string,"p_installment_id": string,"p_reason": string }; Returns: Json
                           },
"alerts_counts":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"approval_request":
{ Args: { "p_approver_member_id": string,"p_company_id": string,"p_permission": string,"p_pin": string }; Returns: Json
                           },
"approval_request_v2":
{ Args: { "p_approver_member_id": string,"p_company_id": string,"p_context": Json,"p_permission": string,"p_pin": string }; Returns: Json
                           },
"attendance_import":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"attendance_record":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"audit_log_list":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"barcode_generate":
{ Args: { "p_company_id": string,"p_item_unit_id": string }; Returns: string
                           },
"barcode_generate_v2":
{ Args: { "p_company_id": string,"p_item_unit_id": string,"p_request_id"?: string }; Returns: string
                           },
"branch_price_set":
{ Args: { "p_branch_id": string,"p_company_id": string,"p_item_unit_id": string,"p_price": number,"p_price_list_id": string }; Returns: Json
                           },
"branch_upsert":
{ Args: { "p_branch": Json,"p_company_id": string }; Returns: Json
                           },
"cash_account_upsert":
{ Args: { "p_cash_account": Json,"p_company_id": string }; Returns: Json
                           },
"cash_checked_post":
{ Args: { "p_action": string,"p_args": Json,"p_company_id": string,"p_options"?: Json }; Returns: Json
                           },
"company_profile_update":
{ Args: { "p_company_id": string,"p_profile": Json }; Returns: Json
                           },
"company_update_settings":
{ Args: { "p_company_id": string,"p_settings": Json }; Returns: Json
                           },
"customer_deactivate":
{ Args: { "p_company_id": string,"p_customer_id": string }; Returns: Json
                           },
"customer_national_id":
{ Args: { "p_company_id": string,"p_customer_id": string }; Returns: Json
                           },
"customer_opening_set":
{ Args: { "p_company_id": string,"p_opening": Json }; Returns: Json
                           },
"customer_opening_undo":
{ Args: { "p_company_id": string,"p_opening_id": string,"p_reason": string }; Returns: Json
                           },
"customer_receipt_post":
{ Args: { "p_company_id": string,"p_receipt": Json }; Returns: Json
                           },
"customer_statement":
{ Args: { "p_company_id": string,"p_customer_id": string,"p_from"?: string,"p_to"?: string }; Returns: Json
                           },
"customer_upsert":
{ Args: { "p_company_id": string,"p_customer": Json }; Returns: Json
                           },
"delivery_load":
{ Args: { "p_company_id": string,"p_invoice_id": string }; Returns: Json
                           },
"delivery_note_post":
{ Args: { "p_company_id": string,"p_note": Json }; Returns: Json
                           },
"delivery_note_reverse":
{ Args: { "p_company_id": string,"p_note_id": string,"p_reason": string,"p_request_id": string }; Returns: Json
                           },
"department_upsert":
{ Args: { "p_company_id": string,"p_department": Json }; Returns: Json
                           },
"document_attachment_add":
{ Args: { "p_company_id": string,"p_document_id": string,"p_document_type": string,"p_file_name": string,"p_path": string }; Returns: Json
                           },
"document_attachment_remove":
{ Args: { "p_attachment_id": string,"p_company_id": string }; Returns: Json
                           },
"document_view":
{ Args: { "p_company_id": string,"p_doc_id": string,"p_doc_type": string }; Returns: Json
                           },
"employee_component_set":
{ Args: { "p_company_id": string,"p_component": Json,"p_employee_id": string }; Returns: Json
                           },
"employee_identity_set":
{ Args: { "p_company_id": string,"p_identity": Json }; Returns: Json
                           },
"employee_salary_set":
{ Args: { "p_company_id": string,"p_employee_id": string,"p_salary": Json }; Returns: Json
                           },
"employee_upsert":
{ Args: { "p_company_id": string,"p_employee": Json }; Returns: Json
                           },
"exchange_rate_set":
{ Args: { "p_company_id": string,"p_currency": string,"p_rate": number }; Returns: Json
                           },
"expense_distribution_cancel":
{ Args: { "p_company_id": string,"p_distribution_id": string,"p_reason": string,"p_request_id": string }; Returns: Json
                           },
"expense_distribution_post":
{ Args: { "p_company_id": string,"p_distribution": Json }; Returns: Json
                           },
"expense_distributions_read":
{ Args: { "p_company_id": string,"p_filters": Json }; Returns: Json
                           },
"fiscal_period_close":
{ Args: { "p_company_id": string,"p_period_id": string }; Returns: Json
                           },
"fiscal_period_reopen":
{ Args: { "p_company_id": string,"p_period_id": string,"p_reason": string }; Returns: Json
                           },
"fiscal_year_close":
{ Args: { "p_company_id": string,"p_year_id": string }; Returns: Json
                           },
"hr_settings_set":
{ Args: { "p_company_id": string,"p_settings": Json }; Returns: Json
                           },
"import_account_set":
{ Args: { "p_account_id": string,"p_basis": string,"p_company_id": string }; Returns: Json
                           },
"import_customers_apply":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"import_customers_validate":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"import_employees_apply":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"import_employees_validate":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"import_expense_cancel":
{ Args: { "p_company_id": string,"p_expense_id": string,"p_reason": string,"p_request_id": string }; Returns: Json
                           },
"import_expense_post":
{ Args: { "p_company_id": string,"p_expense": Json }; Returns: Json
                           },
"import_items_apply":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"import_items_validate":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"import_suppliers_apply":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"import_suppliers_validate":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"item_category_upsert":
{ Args: { "p_category": Json,"p_company_id": string }; Returns: Json
                           },
"item_lookup":
{ Args: { "p_branch_id": string,"p_company_id": string,"p_price_list_id"?: string,"p_query": string }; Returns: Json
                           },
"item_prices_bulk_update":
{ Args: { "p_company_id": string,"p_percent": number,"p_request_id"?: string,"p_scope": Json }; Returns: Json
                           },
"item_upsert":
{ Args: { "p_company_id": string,"p_item": Json }; Returns: Json
                           },
"journal_list":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"journal_post":
{ Args: { "p_company_id": string,"p_entry_id": string }; Returns: Json
                           },
"journal_reverse":
{ Args: { "p_company_id": string,"p_entry_id": string,"p_reason": string }; Returns: Json
                           },
"journal_save_draft":
{ Args: { "p_company_id": string,"p_entry": Json }; Returns: Json
                           },
"leave_type_upsert":
{ Args: { "p_company_id": string,"p_leave_type": Json }; Returns: Json
                           },
"member_accept_invitation":
{ Args: { "p_member_id": string }; Returns: Json
                           },
"member_accept_invite":
{ Args: { "p_token": string }; Returns: Json
                           },
"member_change_pin":
{ Args: { "p_company_id": string,"p_current_pin": string,"p_new_pin": string }; Returns: Json
                           },
"member_clear_pin":
{ Args: { "p_company_id": string,"p_member_id": string }; Returns: Json
                           },
"member_clear_pos_pin":
{ Args: { "p_company_id": string,"p_member_id": string }; Returns: Json
                           },
"member_first_seen":
{ Args: { "p_company_id": string }; Returns: Json
                           },
"member_invite":
{ Args: { "p_branch_ids": (string)[],"p_company_id": string,"p_email": string,"p_role": string }; Returns: Json
                           },
"member_invite_cancel":
{ Args: { "p_company_id": string,"p_member_id": string }; Returns: Json
                           },
"member_invite_mail_mark":
{ Args: { "p_company_id": string,"p_expires_at": string,"p_member_id": string,"p_sent"?: boolean }; Returns: Json
                           },
"member_invite_preview":
{ Args: { "p_code_asked"?: boolean,"p_token": string }; Returns: Json
                           },
"member_invite_reissue":
{ Args: { "p_company_id": string,"p_member_id": string }; Returns: Json
                           },
"member_invites":
{ Args: { "p_company_id": string }; Returns: Json
                           },
"member_reactivate":
{ Args: { "p_company_id": string,"p_member_id": string }; Returns: Json
                           },
"member_set_pin":
{ Args: { "p_company_id": string,"p_pin": string }; Returns: Json
                           },
"member_suspend":
{ Args: { "p_company_id": string,"p_member_id": string }; Returns: Json
                           },
"member_update":
{ Args: { "p_company_id": string,"p_member_id": string,"p_patch": Json }; Returns: Json
                           },
"my_effective_permissions":
{ Args: { "p_company_id": string }; Returns: Json
                           },
"my_invitations":
{ Args: Record<PropertyKey, never>; Returns: Json
                           },
"my_pin_status":
{ Args: { "p_company_id": string }; Returns: Json
                           },
"onboarding_create_company":
{ Args: { "p_payload": Json }; Returns: Json
                           },
"opening_balances_apply":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"opening_balances_undo":
{ Args: { "p_company_id": string,"p_reason": string }; Returns: Json
                           },
"opening_balances_validate":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"opening_stock_apply":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"opening_stock_undo":
{ Args: { "p_company_id": string,"p_opening_id": string,"p_reason": string }; Returns: Json
                           },
"opening_stock_validate":
{ Args: { "p_company_id": string,"p_rows": Json }; Returns: Json
                           },
"party_category_upsert":
{ Args: { "p_category": Json,"p_company_id": string }; Returns: Json
                           },
"pay_component_upsert":
{ Args: { "p_company_id": string,"p_component": Json }; Returns: Json
                           },
"payroll_line_adjust":
{ Args: { "p_adjustment": Json,"p_company_id": string,"p_line_id": string }; Returns: Json
                           },
"payroll_run_approve":
{ Args: { "p_company_id": string,"p_run_id": string }; Returns: Json
                           },
"payroll_run_cancel":
{ Args: { "p_company_id": string,"p_reason": string,"p_run_id": string }; Returns: Json
                           },
"payroll_run_correct":
{ Args: { "p_company_id": string,"p_reason": string,"p_run_id": string }; Returns: Json
                           },
"payroll_run_create":
{ Args: { "p_branch_id"?: string,"p_company_id": string,"p_month": string }; Returns: Json
                           },
"payroll_run_pay":
{ Args: { "p_cash_account_id": string,"p_company_id": string,"p_employee_ids"?: (string)[],"p_run_id": string }; Returns: Json
                           },
"payroll_run_recalculate":
{ Args: { "p_company_id": string,"p_run_id": string }; Returns: Json
                           },
"pos_bootstrap":
{ Args: { "p_company_id": string,"p_terminal_id": string }; Returns: Json
                           },
"pos_delta":
{ Args: { "p_company_id": string,"p_since": string,"p_terminal_id": string }; Returns: Json
                           },
"pos_pin_set":
{ Args: { "p_company_id": string,"p_current_pin"?: string,"p_pin": string }; Returns: Json
                           },
"pos_quick_buttons_set":
{ Args: { "p_branch_id": string,"p_buttons": Json,"p_company_id": string }; Returns: Json
                           },
"pos_shift_close":
{ Args: { "p_company_id": string,"p_counted_cash": number,"p_shift_id": string }; Returns: Json
                           },
"pos_shift_open":
{ Args: { "p_company_id": string,"p_opening_cash": number,"p_terminal_id": string }; Returns: Json
                           },
"pos_sync":
{ Args: { "p_batch": Json,"p_company_id": string,"p_terminal_id": string }; Returns: Json
                           },
"price_list_upsert":
{ Args: { "p_company_id": string,"p_price_list": Json }; Returns: Json
                           },
"public_document_view":
{ Args: { "p_token": string }; Returns: Json
                           },
"purchase_claim_cancel":
{ Args: { "p_claim_id": string,"p_company_id": string,"p_reason": string,"p_request_id": string }; Returns: Json
                           },
"purchase_claim_post":
{ Args: { "p_claim": Json,"p_company_id": string }; Returns: Json
                           },
"purchase_claim_settle":
{ Args: { "p_company_id": string,"p_settle": Json }; Returns: Json
                           },
"purchase_claim_settlement_cancel":
{ Args: { "p_company_id": string,"p_reason": string,"p_request_id": string,"p_settlement_id": string }; Returns: Json
                           },
"purchase_import_set":
{ Args: { "p_company_id": string,"p_import": Json,"p_invoice_id": string }; Returns: Json
                           },
"purchase_invoice_cancel":
{ Args: { "p_company_id": string,"p_invoice_id": string,"p_reason": string }; Returns: Json
                           },
"purchase_invoice_post":
{ Args: { "p_company_id": string,"p_invoice_id": string,"p_request_id": string }; Returns: Json
                           },
"purchase_invoice_save_draft":
{ Args: { "p_company_id": string,"p_invoice": Json }; Returns: Json
                           },
"purchase_order_close":
{ Args: { "p_company_id": string,"p_order_id": string,"p_reason": string }; Returns: Json
                           },
"purchase_order_from_shortages":
{ Args: { "p_company_id": string,"p_warehouse_id": string }; Returns: Json
                           },
"purchase_order_save":
{ Args: { "p_company_id": string,"p_order": Json }; Returns: Json
                           },
"purchase_return_post":
{ Args: { "p_company_id": string,"p_request_id": string,"p_return": Json }; Returns: Json
                           },
"receipt_load":
{ Args: { "p_company_id": string,"p_invoice_id": string }; Returns: Json
                           },
"receipt_note_post":
{ Args: { "p_company_id": string,"p_note": Json }; Returns: Json
                           },
"receipt_note_reverse":
{ Args: { "p_company_id": string,"p_note_id": string,"p_reason": string,"p_request_id": string }; Returns: Json
                           },
"report_advances":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_ap_aging":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_ar_aging":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_attendance":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_balance_sheet":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_cash_movement":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_count_differences":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_expiry":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_fx_differences":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_general_ledger":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_goods_in_transit":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_import_costs":
{ Args: { "p_company_id": string,"p_invoice_id": string }; Returns: Json
                           },
"report_import_expenses":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_income_ranges":
{ Args: { "p_company_id": string,"p_filters": Json }; Returns: Json
                           },
"report_income_statement":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_interbranch":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_item_card":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_item_profitability":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_leave_balances":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_low_stock":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_negative_stock":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_owner_dashboard":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_payroll_summary":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_purchases_summary":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_sales_summary":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_shift_z":
{ Args: { "p_company_id": string,"p_shift_id": string }; Returns: Json
                           },
"report_slow_moving":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_stock_balances":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_stock_slips":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_stock_valuation":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_tax":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_trial_balance":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_unallocated_import_expenses":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_undelivered_sales":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_unreceived_purchases":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"report_write_offs":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"role_override_set":
{ Args: { "p_company_id": string,"p_granted": boolean,"p_permission": string,"p_role": string }; Returns: Json
                           },
"sales_invoice_cancel":
{ Args: { "p_company_id": string,"p_invoice_id": string,"p_reason": string }; Returns: Json
                           },
"sales_invoice_post":
{ Args: { "p_approval"?: Json,"p_company_id": string,"p_invoice_id": string }; Returns: Json
                           },
"sales_invoice_save_draft":
{ Args: { "p_company_id": string,"p_invoice": Json }; Returns: Json
                           },
"sales_invoices_by_po":
{ Args: { "p_company_id": string,"p_q": string }; Returns: {
              "approved_by": string | null,
"balance_due": number,
"branch_id": string,
"cancel_reason": string | null,
"cancelled_at": string | null,
"cancelled_by": string | null,
"cashier_member_id": string | null,
"change_amount": number,
"client_created_at": string | null,
"client_request_id": string | null,
"cogs_entry_id": string | null,
"cogs_reversal_entry_id": string | null,
"company_id": string,
"created_at": string,
"created_by": string | null,
"currency": string,
"customer_id": string,
"customer_po_number": string | null,
"delivery_mode": string,
"discount_total": number,
"draft_payments": Json | null,
"due_date": string | null,
"exchange_rate": number | null,
"id": string,
"invoice_date": string | null,
"invoice_discount": number,
"journal_entry_id": string | null,
"notes": string | null,
"number": string | null,
"origin": string,
"paid_amount": number,
"party_snapshot": Json | null,
"pos_shift_client_uuid": string | null,
"posted_at": string | null,
"posted_by": string | null,
"price_list_id": string | null,
"price_rate": number | null,
"quote_id": string | null,
"request_hash": string | null,
"reversal_entry_id": string | null,
"seller_snapshot": Json | null,
"shift_id": string | null,
"status": string,
"subtotal": number,
"tax_total": number,
"terminal_id": string | null,
"total": number,
"total_base": number | null,
"updated_at": string,
"updated_by": string | null,
"warehouse_id": string
            }[]
                          SetofOptions: {
        from: "*"
        to: "sales_invoices"
        isOneToOne: false
        isSetofReturn: true
      } },
"sales_quote_save":
{ Args: { "p_company_id": string,"p_quote": Json }; Returns: Json
                           },
"sales_quote_to_invoice":
{ Args: { "p_company_id": string,"p_quote_id": string }; Returns: string
                           },
"sales_quotes_by_po":
{ Args: { "p_company_id": string,"p_q": string }; Returns: {
              "branch_id": string,
"client_request_id": string | null,
"company_id": string,
"created_at": string,
"created_by": string | null,
"currency": string,
"customer_id": string,
"customer_po_number": string | null,
"discount_total": number,
"id": string,
"invoice_discount": number,
"notes": string | null,
"number": string,
"party_snapshot": Json | null,
"price_list_id": string | null,
"price_rate": number | null,
"quote_date": string,
"request_hash": string | null,
"seller_snapshot": Json | null,
"status": string,
"subtotal": number,
"tax_total": number,
"total": number,
"updated_at": string,
"updated_by": string | null,
"valid_until": string | null
            }[]
                          SetofOptions: {
        from: "*"
        to: "sales_quotes"
        isOneToOne: false
        isSetofReturn: true
      } },
"sales_return_post":
{ Args: { "p_approval"?: Json,"p_company_id": string,"p_return": Json }; Returns: Json
                           },
"scale_barcode_parse":
{ Args: { "p_barcode": string,"p_company_id": string }; Returns: Json
                           },
"share_link_create":
{ Args: { "p_company_id": string,"p_doc_id": string,"p_doc_type": string }; Returns: string
                           },
"share_link_revoke":
{ Args: { "p_company_id": string,"p_doc_id": string,"p_doc_type": string }; Returns: Json
                           },
"stock_adjustment_cancel":
{ Args: { "p_adjustment_id": string,"p_company_id": string,"p_reason"?: string }; Returns: Json
                           },
"stock_adjustment_post":
{ Args: { "p_adjustment_id": string,"p_approval"?: Json,"p_company_id": string,"p_request_id"?: string }; Returns: Json
                           },
"stock_adjustment_reverse":
{ Args: { "p_adjustment_id": string,"p_approval"?: Json,"p_company_id": string,"p_reason": string,"p_request_id"?: string }; Returns: Json
                           },
"stock_adjustment_save_draft":
{ Args: { "p_adjustment": Json,"p_company_id": string }; Returns: Json
                           },
"stock_count_cancel":
{ Args: { "p_company_id": string,"p_count_id": string,"p_reason"?: string }; Returns: Json
                           },
"stock_count_late_sales":
{ Args: { "p_company_id": string }; Returns: Json
                           },
"stock_count_post":
{ Args: { "p_company_id": string,"p_count_id": string }; Returns: Json
                           },
"stock_count_record":
{ Args: { "p_company_id": string,"p_count_id": string,"p_lines": Json }; Returns: Json
                           },
"stock_count_review":
{ Args: { "p_company_id": string,"p_count_id": string }; Returns: Json
                           },
"stock_count_start":
{ Args: { "p_company_id": string,"p_scope": Json,"p_warehouse_id": string }; Returns: Json
                           },
"stock_count_submit":
{ Args: { "p_company_id": string,"p_count_id": string }; Returns: Json
                           },
"stock_transfer_cancel":
{ Args: { "p_company_id": string,"p_reason"?: string,"p_transfer_id": string }; Returns: Json
                           },
"stock_transfer_destinations":
{ Args: { "p_company_id": string }; Returns: Json
                           },
"stock_transfer_receive":
{ Args: { "p_approval"?: Json,"p_company_id": string,"p_lines": Json,"p_transfer_id": string }; Returns: Json
                           },
"stock_transfer_save_draft":
{ Args: { "p_company_id": string,"p_transfer": Json }; Returns: Json
                           },
"stock_transfer_send":
{ Args: { "p_company_id": string,"p_transfer_id": string }; Returns: Json
                           },
"stock_voucher_cancel":
{ Args: { "p_company_id": string,"p_reason"?: string,"p_voucher_id": string }; Returns: Json
                           },
"stock_voucher_get":
{ Args: { "p_company_id": string,"p_voucher_id": string }; Returns: Json
                           },
"stock_voucher_list":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"stock_voucher_post":
{ Args: { "p_company_id": string,"p_request_id"?: string,"p_voucher_id": string }; Returns: Json
                           },
"stock_voucher_reason_list":
{ Args: { "p_company_id": string,"p_filters"?: Json }; Returns: Json
                           },
"stock_voucher_reason_upsert":
{ Args: { "p_company_id": string,"p_reason": Json }; Returns: Json
                           },
"stock_voucher_save_draft":
{ Args: { "p_company_id": string,"p_voucher": Json }; Returns: Json
                           },
"subscription_overview":
{ Args: { "p_company_id": string }; Returns: Json
                           },
"subscription_request_submit":
{ Args: { "p_company_id": string,"p_payload": Json }; Returns: Json
                           },
"supplier_deactivate":
{ Args: { "p_company_id": string,"p_supplier_id": string }; Returns: Json
                           },
"supplier_opening_set":
{ Args: { "p_company_id": string,"p_opening": Json }; Returns: Json
                           },
"supplier_opening_undo":
{ Args: { "p_company_id": string,"p_opening_id": string,"p_reason": string }; Returns: Json
                           },
"supplier_payment_post":
{ Args: { "p_company_id": string,"p_payment": Json }; Returns: Json
                           },
"supplier_statement":
{ Args: { "p_company_id": string,"p_from"?: string,"p_supplier_id": string,"p_to"?: string }; Returns: Json
                           },
"supplier_upsert":
{ Args: { "p_company_id": string,"p_supplier": Json }; Returns: Json
                           },
"sync_issue_resolve":
{ Args: { "p_action": string,"p_company_id": string,"p_issue_id": string,"p_payload"?: Json,"p_reason"?: string }; Returns: Json
                           },
"tax_kind_correct":
{ Args: { "p_company_id": string,"p_kind": string,"p_reason": string,"p_tax_id": string }; Returns: Json
                           },
"tax_upsert":
{ Args: { "p_company_id": string,"p_tax": Json }; Returns: Json
                           },
"terminal_approve":
{ Args: { "p_company_id": string,"p_terminal_id": string }; Returns: Json
                           },
"terminal_register":
{ Args: { "p_branch_id": string,"p_company_id": string,"p_fingerprint": string,"p_name": string }; Returns: Json
                           },
"terminal_reinstate":
{ Args: { "p_company_id": string,"p_terminal_id": string }; Returns: Json
                           },
"terminal_revoke":
{ Args: { "p_company_id": string,"p_terminal_id": string }; Returns: Json
                           },
"unit_upsert":
{ Args: { "p_company_id": string,"p_unit": Json }; Returns: Json
                           },
"voucher_cancel":
{ Args: { "p_company_id": string,"p_reason": string,"p_voucher_id": string }; Returns: Json
                           },
"voucher_post":
{ Args: { "p_company_id": string,"p_voucher_id": string }; Returns: Json
                           },
"voucher_save_draft":
{ Args: { "p_company_id": string,"p_voucher": Json }; Returns: Json
                           },
"warehouse_upsert":
{ Args: { "p_company_id": string,"p_warehouse": Json }; Returns: Json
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
type DatabaseWithoutInternals = Omit<Database, '__InternalSupabase'>
type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]
export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never = never
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
  ? (DefaultSchema["Tables"] & DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
      Row: infer R
    }
    ? R
    : never
  : never
export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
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
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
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
  EnumName extends DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never = never
> = DefaultSchemaEnumNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
  ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
  : never
export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never = never
> = PublicCompositeTypeNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
  ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
  : never
export const Constants = {
  "public": {
          Enums: {
          }
        }
} as const
