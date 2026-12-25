"""P2/FIX-04: compare actual role workspaces and shared component computed styles.
Pinned pre-change tree, network-isolated Chrome fixtures, no operating writes.
Record CSSOM cascade including injected styles; keep actual before/after screenshots.
"""
import ast, json, os, re, subprocess, hashlib
from pathlib import Path
from datetime import datetime, timezone
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
from playwright.sync_api import sync_playwright
from PIL import Image, ImageChops

root=Path(os.environ.get('P2_ROOT',Path(__file__).resolve().parents[1]))
base=Path(os.environ['P2_BASELINE'])
out=root/'p2-evidence';out.mkdir(exist_ok=True)
report=json.loads((root/'docs/implementation/P2-css-consolidation-20261125.json').read_text())
def strip(s):
 return re.sub(r'<style\b[^>]*>[\s\S]*?</style>','',s,flags=re.I).replace('<link rel="stylesheet" href="./styles/luxe-p2-components.css?v=20261125-p2">\n','')
current_html=strip((root/'index.html').read_text())
baseline_html=strip((base/'index.html').read_text())
if os.environ.get('P2_FF360_REGRESSION')=='1':
 # The institutional shell intentionally differs from closed P2. Preserve the
 # historical test above/below; for this release allow only exact reviewed
 # source hunks against a pinned institutional tree, including all inline CSS.
 delta=json.loads((root/'docs/implementation/FF360-P2-reviewed-source-delta-20261204.json').read_text())
 assert delta['base_commit']==os.environ['P2_FF360_BASE_SHA']
 assert [h['id'] for h in delta['hunks']]==["FF360_DEC258_01","FF360_DEC258_02","FF360_DEC258_03","FF360_DEC258_04","FF360_DEC258_05","FF360_DEC258_06","FF360_DEC258_07","FF360_DEC258_08","FF360_DEC258_09","FF360_DEC258_10","FF360_DEC258_11","FF360_DEC258_12","FF360_DEC258_13","FF360_DEC258_14","FF360_DEC258_15","FF360_DEC258_16","FF360_DEC274_01","FF360_DEC252_01","FF360_DEC252_02","FF360_DEC252_03","FF360_DEC252_04","FF360_DEC252_05","FF360_DEC252_06","FF360_DEC252_07","FF360_DEC252_08","FF360_DEC252_09","FF360_DEC252_10","FF360_DEC252_11","FF360_DEC252_12","FF360_DEC252_13","FF360_DEC252_14","FF360_DEC252_15","FF360_DEC252_16","FF360_DEC252_17","FF360_DEC252_18","FF360_DEC252_19","FF360_DEC252_20","FF360_DEC252_21","FF360_DEC252_22","FF360_DEC252_23","FF360_DEC252_24","FF360_DEC252_25","FF360_DEC252_26","FF360_DEC252_27","FF360_DEC252_28","FF360_DEC252_29","FF360_DEC252_30","FF360_DEC252_31","FF360_DEC252_32","FF360_DEC252_33","FF360_DEC252_34","FF360_DEC252_35","FF360_DEC252_36","central_menu_01","central_menu_02","central_menu_03","central_menu_04","central_menu_05","trial_refusal_01","trial_refusal_02","trial_refusal_03","trial_refusal_04","trial_refusal_05","trial_refusal_06","trial_refusal_07","trial_refusal_08","trial_refusal_09","trial_refusal_10","trial_refusal_11","trial_refusal_12","trial_refusal_13","ux_tasks_01","ux_tasks_02","ux_tasks_03","ux_tasks_04","ux_tasks_05","ux_tasks_06","ux_tasks_07","ux_alerts_01","ux_alerts_02","ux_alerts_03","ux_alerts_04","ux_alerts_05","ux_alerts_06","ux_alerts_07","ux_alerts_08","ux_alerts_09","ux_alerts_10","ux_alerts_11","ux_alerts_12","ux_alerts_13","ux_alerts_14","ux_search_01","ux_search_02","ux_account_01","ux_unsaved_01","ux_unsaved_02","ux_unsaved_03","ux_approvals_01","ux_approvals_02","ux_approvals_03","ux_approvals_04","ux_approvals_05","ux_approvals_06","ux_approvals_07","ux_approvals_08","ux_approvals_09","ux_approvals_10","ux_approvals_11","ux_daily_01","ux_daily_02","ux_daily_03","ux_daily_04","ux_daily_05","ux_daily_06","ux_daily_07","ux_daily_08","ux_daily_09","ux_daily_10","ux_daily_11","ux_daily_12","ux_daily_13","ux_daily_14","ux_daily_15","ux_daily_16","ux_daily_17","ux_daily_18","ux_daily_19","ux_daily_20","ux_daily_21","ux_daily_22","ux_daily_23","ux_daily_24","ux_daily_25","ux_daily_26","ux_daily_27","ux_daily_28","ux_daily_29","ux_daily_30","ux_daily_31","ux_daily_32","ux_daily_33","ux_daily_34","ux_daily_35","ux_daily_36","ux_daily_37","ux_daily_38","ux_daily_39","f12_role_name","f12_phone_header","f12_page_sections","f12_newer_page","owner_dec24b_01","owner_dec24b_02","owner_dec24b_03","owner_dec24b_04","owner_dec24b_05","owner_dec24b_06","owner_dec24b_07","owner_dec24b_08","owner_dec24b_09","owner_dec24b_10","owner_dec24b_11","owner_dec24b_12","owner_dec24b_13","owner_dec24b_14","owner_dec24b_15","owner_dec24b_16","owner_dec24b_17","owner_dec24b_18","owner_dec24b_19","owner_dec24b_20","owner_dec24b_21","owner_dec24b_22","owner_dec24b_23","owner_dec24b_24","owner_dec24b_25","owner_dec24b_26","owner_dec24b_27","owner_dec24b_28","owner_dec24b_29","owner_dec24b_30","f8_expiry_alerts_01","f8_expiry_alerts_02","f8_expiry_alerts_03","f8_expiry_alerts_04","f8_expiry_alerts_05","f8_expiry_alerts_06","f6_with_word_01","f6_with_word_02","f6_with_word_03","f6_with_word_04","f6_with_word_05","f8f9_manager_panels_01","f8f9_manager_panels_02","f8f9_manager_panels_03","f8f9_manager_panels_04","f8f9_manager_panels_05","f8f9_manager_panels_06","f8f9_manager_panels_07","f8f9_manager_panels_08","f8f9_manager_panels_09","f8f9_manager_panels_10","f8f9_manager_panels_11","f8f9_manager_panels_12","f7_offline_start_01","f7_offline_start_02","f7_invoice_sheet_01","f7_invoice_sheet_02","f7_invoice_sheet_03","f7_invoice_sheet_04","f7_invoice_sheet_05","f7_invoice_sheet_06","f7_invoice_sheet_07","f7_invoice_sheet_08","f7_invoice_sheet_09","f7_invoice_sheet_10","f7_invoice_sheet_11","f11_sales_sheet_01","f11_sales_sheet_02","f11_sales_sheet_03","f11_sales_sheet_04","f8_stock_slip_01","f8_stock_slip_02","f8_stock_slip_03","f7_offline_sale","d3_printer_test","f7_print_sheets_01","f7_print_sheets_02","f7_print_sheets_03","f7_print_sheets_04","f7_print_sheets_05","f7_print_sheets_06","f7_print_sheets_07","f7_print_sheets_08","f7_print_sheets_09","f7_print_sheets_10","f7_print_sheets_11","f7_print_sheets_12","f7_print_sheets_13","f7_print_sheets_14","f7_print_sheets_15","f7_cashier_print_buttons","f7_cashier_print_run","f7_cashier_print_end","f7_cashier_print_body","f7_cashier_print_lines","f7_cashier_print_title","f7_cashier_print_sheet","f7_cashier_sale_paint","f7_cashier_sale_readiness","f7_cashier_sale_logic","f7_cashier_sale_panel","f8_consumption_file","f8_consumption_pdf_title","f8_consumption_export","f8_consumption_view","f8_consumption_draw","f8_consumption_validate","f8_consumption_change","f8_consumption_method","f8_consumption_shift","f8_consumption_complete","f8_consumption_request","f8_consumption_option","f8_consumption_contract","f8_sale_build","f8_sale_keys","f8_sale_form","f8_sale_reset","f8_sale_label","f8_sale_result","f8_sale_all_targets","f8_sale_ledger_module","f8_sale_contract","f8_sale_target","f8_sale_ledger","f8_sale_kind","f8_sale_rule","f8_limit_build","f8_limit_keys","f8_limit_form","f8_limit_names","f8_limit_decimal","f8_limit_reset","f8_limit_label","f8_limit_result","f8_limit_all_targets","f8_limit_contract","f8_limit_target","f8_limit_order","f8_limit_rule","f7_settlement_day_note","a05_edit_unknown","a05_edit_reply","a05_delegation_unknown","a05_decision_failed","a05_reject_unknown","a05_approve_unknown","a05_submit_unknown","a05_request_reply","a05_function_reply","f11_ops_csv_label","f11_ops_driver_label","f12_truth_assembly","f12_truth_cycle","f12_truth_late","f12_truth_handover","f12_truth_offer","f12_truth_item","f12_truth_change","f12_truth_assign","f12_truth_transfer","f12_truth_settlement_close","f12_truth_settlement_save","f12_truth_case","f12_truth_orders","f12_truth_access","f12_truth_active","f12_truth_role","f12_truth_clock_out","f12_truth_clock_in","f12_truth_refusal","f12_truth_comment","f12_truth_helper","f10_grievance_safe_retry","f10_grievance_submit_once","f10_fee_safe_retry","f10_fee_submit_once","f10_note_safe_retry","f10_note_recovered","f10_note_submit_once","f10_comment_retry_notice","f10_comment_safe_retry","f10_comment_submit_once","f10_once_helper_refusal","f10_once_helper_scope","f12_no_answer_employee","f12_no_answer_join","f12_no_answer_login","f12_no_answer_rpc","f10_case_comment_unclear","f10_customer_note_unclear","f10_fee_evidence_unclear","f10_driver_grievance_unclear","f6_submit_once_helper","f6_case_submit_once","f6_case_recovered_notice","f6_case_unclear_safe_retry","f10_case_unclear_save_notice","f6_addition_replay_submit","f6_addition_replay_guard_note","f6_addition_replay_guard_call","f6_addition_replay_regular_notice","f6_addition_replay_late_notice","f6_change_request_items_only","f6_parser_named_helper","f6_parser_symbol_joined_items","f6_parser_numeric_area","f6_parser_unsafe_item_line","f6_parser_clean_line","f6_parser_fee_currency","f6_parser_contact_labels","f6_parser_item_loss_helpers","d3_thermal_print_android_shell","c2_supabase_js_sri","f6_parser_explicit_decimal_price","f6_parser_joined_catalog_labels","f6_late_addition_revalidate_preview","f6_regular_addition_verified_ack","f6_addition_native_preview_scope","f6_change_request_review_and_lease","f6_reservation_review_evidence","f9_leave_reference_expiry_lease","f9_leave_reference_expiry_state","f9_month_evidence_expiry_state","f9_month_evidence_expiry_timer","f9_month_evidence_expiry_export","f9_month_evidence_expiry_mismatch","d166_retire_legacy_progress_runtime","d166_governance_evidence_refresh","d166_governance_evidence_mount","d166_remove_legacy_progress_export_scope","f1_google_oauth_mount","f1_google_oauth_refresh","f1_google_oauth_panel","f11_institutional_scope_summary_existing_a08","f11_stock_and_four_source_institutional_evidence","f11_custom_multi_domain_render_signature","f11_custom_multi_domain_sources","d161_evidence_pdf_preserve_full","d161_evidence_bound_2000","d161_weighted_scope_reset","d161_weighted_worklist","f5_signed_offer_reference_mount","f5_signed_offer_reference_refresh","f5_signed_offer_reference_ui","d157_scoped_order_search","f11_custom_readiness_export","f11_custom_readiness_controls","f11_custom_readiness_invalid_clear","f3_db06_branch_comparison_helper","f3_db06_branch_comparison_refresh","f3_db06_branch_comparison_mount","f11_scoped_financial_shift_payment_report_panel","f11_scoped_financial_report_refresh","f11_scoped_financial_report_module","f8_purchase_cost_evidence_ui","f8_manager_workspace_panel","f8_manager_scope_refresh","f8_manager_module_mount","f7_driver_reconcile_reset","f7_driver_reconcile_nav","f7_driver_reconcile_pick","f7_driver_reconcile_render","f7_driver_reconcile_logic","f7_financial_workspace_expiry","f7_financial_workspace_scope","f7_financial_workspace_render","f7_financial_workspace_panel","f7_linked_persist_panel","f7_cashier_persist_logic","f7_cashier_persist_clear_action","f7_cashier_persist_row_edit_guard","f7_cashier_persist_clear_state","f7_cashier_persist_verify_action_guard","f7_cashier_persist_print_lock","f7_cashier_persist_verify_lock","f7_cashier_persist_verify_proof","f7_cashier_persist_picker_context","f7_cashier_persist_controls","f11_scoped_pdf_revalidation","f11_readiness_pdf_control","f11_gl_pdf_control","f11_scoped_pdf_asset_version","f4_f8_material_batch_exports","f4_f8_material_batch_preview","f12_field_evidence_controls","f12_field_evidence_fresh_export","f9_scoped_daily_worklist","f11_daily_worklist_export","f9_daily_worklist_panel","f11_native_workbook_asset_version","f11_scoped_workbook_export","f11_native_workbook_controls","f12_current_acceptance_markup","f12_current_acceptance_logic","f9_elapsed_month_coverage","f11_elapsed_month_export","f7_cashier_server_preview_scope_refresh","f7_cashier_server_preview_payment_reset","f7_cashier_server_preview_payment_invalid","f7_cashier_server_preview_contract","f7_cashier_server_preview_control","f11_legacy_report_print_final_scope","f11_legacy_report_print_quality_scope","f11_legacy_report_print_money","f11_legacy_report_print_scope","f11_legacy_report_reset_clear","f11_legacy_report_filter_clear","f11_legacy_report_csv_revalidate","f11_legacy_report_request_freshness","f11_legacy_report_kpi_null","f11_legacy_report_money_null","f11_legacy_report_nav_scope","f11_legacy_report_scope_state","d132_service_reference_helpers","d132_service_reference_refresh","d132_service_reference_host","d129_reference_queue_export","d129_reference_queue_panel","d129_reference_queue_validator","d129_atomic_request_status_before_retry","d129_periodic_poll_offline_guard","d129_initial_snapshot_confirmed_state","d129_initial_snapshot_network_epoch","d129_staff_snapshot_reset_on_session_change","d129_staff_snapshot_confirmed_connection_state","approved_manifest_opening_scope_panel","approved_manifest_warehouse_scope_panel","approved_manifest_local_picker_pair_1","approved_manifest_local_picker_pair_0","approved_manifest_linked_source_panel","approved_branch_manifest_validation","approved_branch_manifest_receipt_scope","approved_branch_manifest_gl_export","approved_branch_manifest_readiness_export","linked_pos_expiry","linked_pos_scope_refresh","linked_pos_sales_module","linked_pos_panel","manager_pos_scope_expiry","manager_pos_picker_stale_scope","manager_pos_picker_transfer","manager_pos_picker_replace_only","manager_pos_picker_apply","manager_pos_picker_context","manager_pos_scope_refresh","manager_pos_sales_module","manager_pos_preview_panel","native_pos_payment_plan_panel","native_pos_draft_memory","native_pos_draft_day_reset","native_pos_draft_canonical_rows","native_pos_readiness_label","native_pos_readiness_validation","native_pos_readiness_render","native_pos_readiness_expiry","native_pos_local_preview_panel","native_pos_local_preview_context","native_pos_local_preview_render","native_pos_local_preview_replace_only","native_pos_local_preview_transfer","native_pos_local_preview_scope_scan","native_pos_local_preview_session_reset","offer_draft_gate_notice","offer_draft_gate_save","offer_draft_gate_toggle","offer_draft_save_inactive","offer_draft_gate_handler","offer_review_manager_summary_validation","offer_review_manager_summary_render","progress_dashboard_governance_panel","progress_dashboard_refresh","progress_dashboard_manager_read_validation","structural_master_preview_manager_panel","structural_master_preview_global_scope_reset","pos_receipt_validated_preview_and_print","pos_receipt_sales_cache_and_cleanup","pos_receipt_sales_panel","gl_period_exact_report_validation_and_export","gl_period_report_cache_key","gl_period_accounting_and_reports","reference_sync_validated_global_health","reference_sync_integration_render","reference_sync_integration_host","reference_sync_report_cache_key","reference_sync_report_panel","reference_sync_csv_global","branch_manager_fold_clear_and_rebuild","branch_manager_fold_preserve_controls","branch_manager_fold_preserve_append","branch_manager_fold_denial_reset","stock_limit_review_validated_panel","stock_limit_review_scoped_csv","stock_limit_review_inventory_and_reports","hr_day_review_validated_panel","hr_day_review_scoped_csv","hr_day_review_module_and_reports","stock_count_review_validated_readonly_panel","stock_count_review_scoped_csv","stock_count_review_inventory_and_reports","settings_overlay_preserve_route","branch_manager_scoped_read_only_overview","linked_standalone_bread_compatibility","pos_journal_review_validated_and_readonly_render","pos_journal_sales_and_cashbox_panel","pos_journal_report_cache_key","material_reference_preview_inventory_only","pos_journal_accounting_and_reports","pos_journal_scoped_csv","material_reference_preview_validated_readonly_panel","official_picker_explicit_stale_context_rejection","opening_preview_manager_only_panel","opening_preview_branch_scope_reset","f6_confirmed_action_context","f6_reservation_read_session_epoch","f6_reservation_transition_ack","f6_late_addition_create_ack","f6_late_action_session_lease","f6_late_accept_ack","f6_late_reject_ack","f6_late_invoice_ack","f6_late_pickup_ack","f6_reassign_ack","f6_late_action_current_finish","f6_confirm_break_state","f6_handover_confirm_rating","f6_route_session_reset","f6_route_guarded_load","f6_route_ack_and_readback","f6_rating_dialog_session_reset","luxe15_push_session_bound_lifecycle","luxe15_logout_await_device_cleanup"]
 original=(base/'index.html').read_bytes()
 assert hashlib.sha1(b'blob '+str(len(original)).encode()+b'\x00'+original).hexdigest()==delta['base_index_blob']
 candidate=(root/'index.html').read_text()
 for h in delta['hunks']:
  assert h['after']!=h['before'] and candidate.count(h['after'])==1,h['id']
  candidate=candidate.replace(h['after'],h['before'],1)
 assert candidate.encode('utf-8')==original,'unexpected institutional markup, script or inline style delta'
 # Compare full sets of executable and style assets, not just existing files.
 def app_assets(tree):
  return {str(p.relative_to(tree)):hashlib.sha256(p.read_bytes()).hexdigest()
          for directory in ('scripts','styles','assets')
          for p in (tree/directory).rglob('*') if p.is_file() and p.suffix.lower() in ('.js','.mjs','.css')}
 # Exact reviewed F3/F6/F12 reset-generation delta, no other asset exceptions.
 asset='scripts/luxe-content-studio.js'
 before_asset=(base/asset).read_bytes()
 assert hashlib.sha1(b'blob '+str(len(before_asset)).encode()+b'\x00'+before_asset).hexdigest()=='05e200a678f8fc2d47327d793119396a0007e3df'
 candidate_asset=(root/asset).read_bytes()
 reviewed_asset_hunks=[["context='',last=0,serial=0,session=0,catalog=[]","context='',last=0,serial=0,session=0,resetGeneration=0,catalog=[]"],[" serial++;session++;context='';last=0;values.clear();"," resetGeneration++;serial++;session++;context='';last=0;values.clear();"],[" const who=actor(),role=currentRole();if(!who)return {};\n try{\n  const rows=await rpc('ff_content_effective',{p_branch:reportBranch||null});\n  if(actor()!==who||currentRole()!==role)return {};"," const who=actor(),role=currentRole(),scope=branch(),generation=resetGeneration;if(!who)return {};\n try{\n  const rows=await rpc('ff_content_effective',{p_branch:reportBranch||null});\n  if(generation!==resetGeneration||actor()!==who||currentRole()!==role||branch()!==scope)return {};"]]
 for before,after in reviewed_asset_hunks:
  before=before.encode('utf-8');after=after.encode('utf-8')
  assert before!=after and candidate_asset.count(after)==1,'unexpected session protection asset delta'
  candidate_asset=candidate_asset.replace(after,before,1)
 assert candidate_asset==before_asset,'unexpected content studio asset bytes'
 current_assets=app_assets(root)
 # F6 exact existing unified preview asset: pin both baseline and candidate bytes.
 preview_asset='scripts/luxe-unified-order-inputs-20261123.js'
 preview_before=(base/preview_asset).read_bytes()
 preview_after=(root/preview_asset).read_bytes()
 def preview_blob(raw):return hashlib.sha1(b'blob '+str(len(raw)).encode()+b'\x00'+raw).hexdigest()
 assert preview_blob(preview_before)=='1a5c3e0568415420f8afc647d25b0de3f37041b7'
 assert preview_blob(preview_after)=='09c893f73868131cae201512224ea461d8dd274c'
 current_assets[preview_asset]=hashlib.sha256(preview_before).hexdigest()
 current_assets[asset]=hashlib.sha256(candidate_asset).hexdigest()
 report_asset='scripts/luxe-report-center-20261123.js'
 report_original=(base/report_asset).read_bytes()
 assert hashlib.sha1(b'blob '+str(len(report_original)).encode()+b'\x00'+report_original).hexdigest()=='f73181c73a00dc8671d9fbad220cde027781d6a1'
 report_candidate=(root/report_asset).read_bytes()
 # F11 #431: reverse only the exact notes on limited report tables.
 for before,after in [
  ["],r.staff_grievances)", "],r.staff_grievances,80)"],
  ["],r.grievances)", "],r.grievances,80)"],
  ["],r.complaints)", "],r.complaints,80)"],
  ["],r.cashier_coordination)", "],r.cashier_coordination,100)"],
  ["],r.driver_feedback)", "],r.driver_feedback,100)"],
  ["],r.internal_low_ratings)", "],r.internal_low_ratings,100)"],
  ["],r.low_ratings)", "],r.low_ratings,60)"],
  ["],r.offer_performance)", "],r.offer_performance,40)"],
  ["],r.items)", "],r.items,40)"],
  ["],r.customers)", "],r.customers,40)"],
  ["],r.areas)", "],r.areas,40)"],
  ["],r.service_staff)", "],r.service_staff,70)"],
  ["],r.drivers)", "],r.drivers,100)"],
  ["],r.invoice_review)", "],r.invoice_review,100)"],
  ["],r.free_delivery_orders)", "],r.free_delivery_orders,100)"],
  ["],r.late_orders)", "],r.late_orders,100)"],
  ["],r.cancellations)", "],r.cancellations,70)"],
  ["+'</tr>').join('')+'</tbody></table></div>'}\nfunction cards(", "+'</tr>').join('')+'</tbody></table></div>'+(limit&&rows.length>=limit?'<p class=\"r-muted\">يعرض هذا الجدول '+fmt(limit)+' سطرًا كحد أقصى، وقد توجد سجلات أخرى. قصّر الفترة أو استخدم الفلاتر لعرضها.</p>':'')}\nfunction cards("],
  ["function table(cols,rows){if(!rows?.length)", "// limit: the most rows the server returns for this list. A full list may be incomplete, so say it here and in every export.\nfunction table(cols,rows,limit){if(!rows?.length)"]
 ]:
  assert report_candidate.count(after.encode())==1,'unexpected limited report table delta'
  report_candidate=report_candidate.replace(after.encode(),before.encode(),1)
 # F11 #405/#406: reverse only the exact reviewed report lifecycle changes.
 for before,after in [
  ["  const rows=exportRows(),blob=format==='xlsx'?excelBlob(rows):new Blob(['\\uFEFF',rows.map(row=>row.map(csvField).join(',')).join('\\r\\n')],{type:'text/csv;charset=utf-8'});\n  const link=document.createElement('a');link.href=URL.createObjectURL(blob);link.download='FreshFries_'+result.from+'_'+result.to+'.'+format;\n  link.click();setTimeout(()=>URL.revokeObjectURL(link.href),5000);\n }catch(e){if(me()===uid)el('ff76Status').textContent=e.message;}\n}\nel('ff76CSV').onclick=()=>exportTable('csv');\nel('ff76Excel').onclick=()=>exportTable('xlsx');\n", "  const rows=exportRows(),blob=format==='xlsx'?excelBlob(rows):new Blob(['\\uFEFF',rows.map(row=>row.map(csvField).join(',')).join('\\r\\n')],{type:'text/csv;charset=utf-8'});\n  const link=document.createElement('a');link.href=URL.createObjectURL(blob);link.download='FreshFries_'+result.from+'_'+result.to+'.'+format;\n  link.click();setTimeout(()=>URL.revokeObjectURL(link.href),5000);\n }catch(e){if(exportCurrent(uid,tag,revision))el('ff76Status').textContent=e.message;}\n}\nel('ff76CSV').onclick=()=>exportTable('csv');\nel('ff76Excel').onclick=()=>exportTable('xlsx');\n"],
  ["};\nwindow.addEventListener('ff-luxe-session-reset',()=>document.querySelectorAll('[data-ff360-pdf-layer]').forEach(x=>x.remove()));\nfunction filterText(){const labels=['ff76Branch','ff76Driver','ffA10Staff','ffA10Area','ffA10Item','ffA10Status'];return labels.filter(id=>el(id).value).map(id=>el(id).selectedOptions[0]?.textContent).filter(Boolean).join(' · ')||'جميع النطاقات المسموحة'}\n async function verifyExport(uid,tag,revision){authorized(uid,tag,revision);if(!result||!identity.startsWith(uid+':'))throw Error('أعد التقرير');if(JSON.stringify(args())!==JSON.stringify(snapshotArgs)){clear();throw Error('تغيرت عوامل التصفية؛ أعد إعداد التقرير')}const prior=result;let check;try{check=await rpc('ff_a10_reporting_center',args())}catch(e){if(me()===uid&&identity===tag){clear();el('ff76Status').textContent='تغيرت الصلاحيات؛ أعد التقرير'}throw e}authorized(uid,tag,revision);if(!exactReportScope(check,snapshotArgs)||check.role!==prior.role||check.access_key!==prior.access_key||JSON.stringify(check.available_sections)!==JSON.stringify(prior.available_sections)){clear();throw Error('تغيرت الصلاحيات أو النطاق؛ أعد إعداد التقرير قبل التصدير')}\n if(!reportAtLeast(check.generated_at,prior.generated_at)){\n  clear();throw Error('وقت بيانات التحقق أقدم من التقرير المعروض. أعد إعداد التقرير.');\n }\n if(!sameReportEvidence(prior,check)){clear();throw Error('تغيرت بيانات التقرير أو تفاصيله؛ أعد إعداده قبل التصدير أو المشاركة')}\n return check.generated_at}\n function sameReportEvidence(prior,check){\n // A branch/role hash alone cannot detect row ownership or note changes.\n", "};\nwindow.addEventListener('ff-luxe-session-reset',()=>document.querySelectorAll('[data-ff360-pdf-layer]').forEach(x=>x.remove()));\nfunction filterText(){const labels=['ff76Branch','ff76Driver','ffA10Staff','ffA10Area','ffA10Item','ffA10Status'];return labels.filter(id=>el(id).value).map(id=>el(id).selectedOptions[0]?.textContent).filter(Boolean).join(' · ')||'جميع النطاقات المسموحة'}\n function exportCurrent(uid,tag,revision){return me()===uid&&identity===tag&&revision===pdfRevision;}\n function rejectExport(msg){clear();el('ff76Status').textContent=msg;throw Error(msg)}\n async function verifyExport(uid,tag,revision){authorized(uid,tag,revision);if(!result||!identity.startsWith(uid+':'))throw Error('أعد التقرير');if(JSON.stringify(args())!==JSON.stringify(snapshotArgs)){rejectExport('تغيرت عوامل التصفية؛ أعد إعداد التقرير')}const prior=result;let check;try{check=await rpc('ff_a10_reporting_center',args())}catch(e){if(me()===uid&&identity===tag){clear();el('ff76Status').textContent='تغيرت الصلاحيات؛ أعد التقرير'}throw e}authorized(uid,tag,revision);if(!exactReportScope(check,snapshotArgs)||check.role!==prior.role||check.access_key!==prior.access_key||JSON.stringify(check.available_sections)!==JSON.stringify(prior.available_sections)){rejectExport('تغيرت الصلاحيات أو النطاق؛ أعد إعداد التقرير قبل التصدير')}\n if(!reportAtLeast(check.generated_at,prior.generated_at)){\n  rejectExport('وقت بيانات التحقق أقدم من التقرير المعروض. أعد إعداد التقرير.');\n }\n if(!sameReportEvidence(prior,check)){rejectExport('تغيرت بيانات التقرير أو تفاصيله؛ أعد إعداده قبل التصدير أو المشاركة')}\n return check.generated_at}\n function sameReportEvidence(prior,check){\n // A branch/role hash alone cannot detect row ownership or note changes.\n"],
  [" }).sort().map(k=>[k,canonical(v[k],group)])):v;\n return details.every(k=>JSON.stringify(canonical(prior[k],k))===JSON.stringify(canonical(check[k],k)));\n }\n function authorized(uid,tag,revision){if(me()!==uid||identity!==tag||revision!==pdfRevision)throw Error('تغير الحساب أو التقرير');if(!snapshotArgs||JSON.stringify(args())!==JSON.stringify(snapshotArgs)){clear();el('ff76Status').textContent='تغيرت عوامل التصفية؛ أعد إعداد التقرير';throw Error('تغيرت عوامل التصفية؛ أعد إعداد التقرير')}}\nasync function producePDF(){if(pdf)return pdf;if(pdfPromise)return pdfPromise;if(!result||!me()||!identity.startsWith(me()+':')||!selected().length)throw Error('أعد التقرير وحدد أقسامه');\nconst uid=me(),tag=identity,revision=pdfRevision;pdfPromise=(async()=>{\n beginPdfRender();let staging,overlay;\n", " }).sort().map(k=>[k,canonical(v[k],group)])):v;\n return details.every(k=>JSON.stringify(canonical(prior[k],k))===JSON.stringify(canonical(check[k],k)));\n }\n function authorized(uid,tag,revision){if(!exportCurrent(uid,tag,revision))throw Error('تغير الحساب أو التقرير');if(!snapshotArgs||JSON.stringify(args())!==JSON.stringify(snapshotArgs)){clear();el('ff76Status').textContent='تغيرت عوامل التصفية؛ أعد إعداد التقرير';throw Error('تغيرت عوامل التصفية؛ أعد إعداد التقرير')}}\nasync function producePDF(){if(pdf)return pdf;if(pdfPromise)return pdfPromise;if(!result||!me()||!identity.startsWith(me()+':')||!selected().length)throw Error('أعد التقرير وحدد أقسامه');\nconst uid=me(),tag=identity,revision=pdfRevision;pdfPromise=(async()=>{\n beginPdfRender();let staging,overlay;\n"],
  [" }finally{overlay?.remove();staging?.remove();endPdfRender()}})();\n try{return await pdfPromise}finally{if(revision===pdfRevision)pdfPromise=null}}\nfunction saveBlob(){if(!pdf||!me()||!identity.startsWith(me()+':'))return;const url=pdfURL||URL.createObjectURL(pdf),a=document.createElement('a');a.href=url;a.download=fileName;a.click();if(!pdfURL)setTimeout(()=>URL.revokeObjectURL(url),5000)}\nasync function download(){if(!pdf||!me())return;const uid=me(),tag=identity,revision=pdfRevision;try{await verifyExport(uid,tag,revision);saveBlob()}catch(e){if(me()===uid)el('ff76Status').textContent=e.message}}\n async function preview(){const uid=me(),tag=identity,revision=pdfRevision;el('ff76Preview').disabled=true;el('ff76Status').textContent='إعداد ملف PDF للمعاينة...';\ntry{await verifyExport(uid,tag,revision);await producePDF();authorized(uid,tag,revision);await verifyExport(uid,tag,revision);authorized(uid,tag,revision);if(!pdfURL)pdfURL=URL.createObjectURL(pdf);el('ff76PDFFrame').src=pdfURL;if(!previewDialog.open)previewDialog.showModal();previewed=true;el('ff76Status').textContent='راجع ملف PDF قبل الإرسال.'}\ncatch(e){if(me()===uid&&tag===identity&&revision===pdfRevision)el('ff76Status').textContent='تعذر إنشاء PDF: '+e.message}finally{if(me()===uid&&tag===identity&&revision===pdfRevision)el('ff76Preview').disabled=!selected().length}}\n", " }finally{overlay?.remove();staging?.remove();endPdfRender()}})();\n try{return await pdfPromise}finally{if(revision===pdfRevision)pdfPromise=null}}\nfunction saveBlob(){if(!pdf||!me()||!identity.startsWith(me()+':'))return;const url=pdfURL||URL.createObjectURL(pdf),a=document.createElement('a');a.href=url;a.download=fileName;a.click();if(!pdfURL)setTimeout(()=>URL.revokeObjectURL(url),5000)}\nasync function download(){if(!pdf||!me())return;const uid=me(),tag=identity,revision=pdfRevision;try{await verifyExport(uid,tag,revision);saveBlob()}catch(e){if(exportCurrent(uid,tag,revision))el('ff76Status').textContent=e.message}}\n async function preview(){const uid=me(),tag=identity,revision=pdfRevision;el('ff76Preview').disabled=true;el('ff76Status').textContent='إعداد ملف PDF للمعاينة...';\ntry{await verifyExport(uid,tag,revision);await producePDF();authorized(uid,tag,revision);await verifyExport(uid,tag,revision);authorized(uid,tag,revision);if(!pdfURL)pdfURL=URL.createObjectURL(pdf);el('ff76PDFFrame').src=pdfURL;if(!previewDialog.open)previewDialog.showModal();previewed=true;el('ff76Status').textContent='راجع ملف PDF قبل الإرسال.'}\ncatch(e){if(me()===uid&&tag===identity&&revision===pdfRevision)el('ff76Status').textContent='تعذر إنشاء PDF: '+e.message}finally{if(me()===uid&&tag===identity&&revision===pdfRevision)el('ff76Preview').disabled=!selected().length}}\n"]
 ]:
  assert report_candidate.count(after.encode())==1,'unexpected report export lifecycle delta'
  report_candidate=report_candidate.replace(after.encode(),before.encode(),1)
 # F11 #402: reverse only the exact quality-action change.
 for before,after in [("function draw(){if(!result)return;","const qualityPending=new Set();\nfunction syncQualityControls(){\n const busy=qualityPending.has(me());\n for(const id of ['ffA10RatingEscalate','ffA10RatingEscalateSave']){const field=el(id);if(field)field.disabled=busy}\n}\nfunction qualityAck(value){\n return !!value&&value.ok===true&&typeof value.already_exists==='boolean'&&typeof value.case_id==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value.case_id);\n}\nasync function escalateQuality(select,btn){\n const who=me(),tag=identity,request=reportRequest,rating=select.value;\n const current=()=>auxCurrent(who,tag,request)&&result.role==='manager'&&selected().includes('ratings');\n if(!current()||!btn.isConnected||qualityPending.has(who)||!rating||!result.internal_low_ratings?.some(r=>r.rating_id===rating))return;\n const note=prompt('اكتب سبب المتابعة التشغيلية دون نقل الملاحظة الخاصة');\n if(note===null||!current()||!btn.isConnected||select.value!==rating||qualityPending.has(who))return;\n const reason=note.trim();\n if(Array.from(reason).length<10||Array.from(reason).length>1000){el('ff76Status').textContent='اكتب سبب متابعة من 10 إلى 1000 حرف.';return}\n qualityPending.add(who);syncQualityControls();el('ff76Status').textContent='جارٍ إنشاء متابعة الجودة...';\n try{\n  const ack=await rpc('ff_a10_escalate_rating',{p_rating:rating,p_note:reason});\n  if(!current())return;\n  if(!qualityAck(ack))throw Error('لم يؤكد الخادم متابعة الجودة');\n  el('ff76Status').textContent=ack.already_exists?'أكد الخادم وجود متابعة سابقة':'أكد الخادم إنشاء متابعة جودة في مركز الشكاوى';\n }catch(e){if(current())el('ff76Status').textContent='لم تتأكد نتيجة متابعة الجودة؛ راجع مركز الشكاوى قبل إعادة المحاولة.'}\n finally{qualityPending.delete(who);syncQualityControls()}\n}\nfunction draw(){if(!result)return;"),(" if(result.role==='manager'&&selected().includes('ratings')&&(result.internal_low_ratings||[]).some(x=>x.rating_id)){const box=document.createElement('div');box.className='r-actions';box.dataset.a10Action='quality';const label=document.createElement('label');label.textContent='تصعيد يدوي لتقييم منخفض (لا يصدّر)';const select=document.createElement('select');select.id='ffA10RatingEscalate';for(const r of result.internal_low_ratings.filter(x=>x.rating_id))select.add(new Option('#'+r.order_number+' — '+r.stars+' نجوم · '+r.rater_role,r.rating_id));label.append(select);const btn=document.createElement('button');btn.type='button';btn.textContent='إنشاء متابعة جودة';btn.onclick=async()=>{const note=prompt('اكتب سبب المتابعة التشغيلية دون نقل الملاحظة الخاصة');if(note===null)return;const who=me(),tag=identity;btn.disabled=true;try{const v=await rpc('ff_a10_escalate_rating',{p_rating:select.value,p_note:note});if(who===me()&&tag===identity){el('ff76Status').textContent=v.already_exists?'توجد متابعة سابقة':'تم إنشاء متابعة جودة في مركز الشكاوى';}}catch(e){if(who===me()&&tag===identity)el('ff76Status').textContent=e.message}finally{btn.disabled=false}};box.append(label,btn);el('ff76Body').append(box)}"," if(result.role==='manager'&&selected().includes('ratings')&&(result.internal_low_ratings||[]).some(x=>x.rating_id)){const box=document.createElement('div');box.className='r-actions';box.dataset.a10Action='quality';const label=document.createElement('label');label.textContent='تصعيد يدوي لتقييم منخفض (لا يصدّر)';const select=document.createElement('select');select.id='ffA10RatingEscalate';for(const r of result.internal_low_ratings.filter(x=>x.rating_id))select.add(new Option('#'+r.order_number+' — '+r.stars+' نجوم · '+r.rater_role,r.rating_id));label.append(select);const btn=document.createElement('button');btn.id='ffA10RatingEscalateSave';btn.type='button';btn.textContent='إنشاء متابعة جودة';btn.onclick=()=>escalateQuality(select,btn);box.append(label,btn);el('ff76Body').append(box);syncQualityControls()}")]:
  before=before.encode('utf-8');after=after.encode('utf-8')
  assert report_candidate.count(after)==1,'unexpected quality action delta'
  report_candidate=report_candidate.replace(after,before,1)
 # F11 #62: reverse the exact grant and preset feedback changes.
 for before,after in [
  [
    "function clearAux(){",
    "function lockGrantFields(locked){\n for(const id of ['ffA10GrantUser','ffA10GrantSection','ffA10GrantAllowed'])el(id).disabled=locked;\n}\nfunction clearAux(){\n lockGrantFields(false);"
  ],
  [
    "el('ffA10GrantSection').onchange=showGrant;",
    "el('ffA10GrantSection').onchange=()=>{showGrant();el('ffA10GrantStatus').textContent=''};\n el('ffA10GrantAllowed').onchange=()=>{el('ffA10GrantStatus').textContent=''};"
  ],
  [
    "  const expected=choice==='inherit'?null:choice==='true';",
    "  lockGrantFields(true);el('ffA10GrantStatus').textContent='جارٍ حفظ التفويض والتحقق منه...';\n  const expected=choice==='inherit'?null:choice==='true';"
  ],
  [
    "\n\n };\nasync function refreshPresets",
    "\n finally{if(auxCurrent(who,tag,req))lockGrantFields(false)}\n };\nasync function refreshPresets"
  ],
  [
    "el('ff76SavePreset').onclick=async()=>{",
    "function clearPresetFeedback(){if(presetTag)el('ff76PresetStatus').textContent=''}\nel('ff76PresetName').oninput=clearPresetFeedback;\nfor(const id of ['ff76Mode','ff76Trend','ff76Choices','ff76PresetList'])el(id).addEventListener('change',clearPresetFeedback);\nel('ff76SavePreset').onclick=async()=>{"
  ],
  [
    "  await rpc('ff_report_preset_save',",
    "  el('ff76PresetStatus').textContent='جارٍ حفظ القالب والتحقق منه...';\n  const previousSelection=el('ff76PresetList').value;\n  await rpc('ff_report_preset_save',"
  ],
  [
    "  el('ff76PresetList').value=title;el('ff76PresetStatus').textContent='حُفظ القالب وتم التحقق منه';",
    "  const edited=el('ff76PresetName').value.trim()!==title||el('ff76Trend').value!==trend||JSON.stringify(selected())!==JSON.stringify(sections);\n  if(el('ff76PresetList').value===previousSelection)el('ff76PresetList').value=title;\n  el('ff76PresetStatus').textContent=edited?'حُفظ القالب السابق وتوجد تعديلات غير محفوظة.':'حُفظ القالب وتم التحقق منه';"
  ]
]:
  assert report_candidate.count(after.encode())==1,'unexpected report feedback delta'
  report_candidate=report_candidate.replace(after.encode(),before.encode(),1)
 # F11 #62: undo only the reviewed approval time boundary.
 for before,after in [
  [
    "  await verifyExport(uid,tag,revision);if(!current()",
    "  const verifiedAt=await verifyExport(uid,tag,revision);if(!current()"
  ],
  [
    "  if(!approvalAck(res,notes,name))",
    "  // The write must follow the last successful scoped read, even if an older approval matches.\n  if(!approvalAck(res,notes,name)||!reportAtLeast(res.approved_at,verifiedAt))"
  ],
  [
    " return true}\n function sameReportEvidence",
    " return check.generated_at}\n function sameReportEvidence"
  ]
]:
  assert report_candidate.count(after.encode())==1,'unexpected approval time boundary delta'
  report_candidate=report_candidate.replace(after.encode(),before.encode(),1)
 # Approval-only readback must preserve the reviewed data.
 for before,after in [["  const edited=el('ff76ManagerNotes')", "  // The save changes approval only. Never present the new totals or rows\n  // as the report the manager reviewed if the source changed during the write.\n  if(JSON.stringify(check.available_sections)!==JSON.stringify(result.available_sections)||!sameReportEvidence({...result,approval:check.approval},check))\n   throw Error('تغيرت بيانات التقرير أو صلاحياته أثناء الحفظ. قد يكون الاعتماد محفوظًا؛ راجع التقرير قبل تكرار العملية.');\n  const edited=el('ff76ManagerNotes')"], [" // A branch/role hash alone", " if(!sameReportEvidence(prior,check)){clear();throw Error('تغيرت بيانات التقرير أو تفاصيله؛ أعد إعداده قبل التصدير أو المشاركة')}\n return true}\n function sameReportEvidence(prior,check){\n // A branch/role hash alone"], [" if(details.some(k=>JSON.stringify(canonical(prior[k],k))!==JSON.stringify(canonical(check[k],k)))){clear();throw Error('تغيرت بيانات التقرير أو تفاصيله؛ أعد إعداده قبل التصدير أو المشاركة')}\n return true}", " return details.every(k=>JSON.stringify(canonical(prior[k],k))===JSON.stringify(canonical(check[k],k)));\n }"]]:
  assert report_candidate.count(after.encode())==1,'unexpected approval snapshot delta'
  report_candidate=report_candidate.replace(after.encode(),before.encode(),1)
 # F11 #62: reverse only the reviewed source timestamp guards.
 for before,after in [["function exactReportScope(data,requested){", "// Both timestamps come from the reporting database. Never order formatted\n// local times or truncate a PostgreSQL fraction to JavaScript milliseconds.\nfunction reportAtLeast(value,floor){\n const a=reportTimeMicros(value),b=reportTimeMicros(floor);\n if(a===null||b===null)return false;\n const [as,af]=a.split(':'),[bs,bf]=b.split(':');\n return Number(as)>Number(bs)||(as===bs&&af>=bf);\n}\nfunction exactReportScope(data,requested){"], ["if(!exactReportScope(check,requested)||check.role!=='manager'", "if(!exactReportScope(check,requested)||!reportAtLeast(check.generated_at,res.approved_at)||!reportAtLeast(check.generated_at,result.generated_at)||check.role!=='manager'"], [" // A branch/role hash alone cannot detect row ownership or note changes.", " if(!reportAtLeast(check.generated_at,prior.generated_at)){\n  clear();throw Error('وقت بيانات التحقق أقدم من التقرير المعروض. أعد إعداد التقرير.');\n }\n // A branch/role hash alone cannot detect row ownership or note changes."]]:
  assert report_candidate.count(after.encode())==1,'unexpected report timestamp guard delta'
  report_candidate=report_candidate.replace(after.encode(),before.encode(),1)
 # F11 mutation acknowledgement/readback: reverse exact reviewed replacements before earlier parity hunks.
 reviewed_mutation_evidence=[["el('ff76SavePreset').onclick=async()=>{\n const title=el('ff76PresetName').value.trim(),sections=selected(),request=reportRequest,viewer=me(),tag=identity;\n if(!auxCurrent(viewer,tag,request)||presetTag!==tag)return;\n if(!title||!sections.length){el('ff76PresetStatus').textContent='أدخل اسم القالب واختر الأقسام';return}\n if(presets.some(p=>p.title===title)&&!confirm('تحديث القالب '+title+'؟'))return;\n if(!auxCurrent(viewer,tag,request)||presetTag!==tag)return;\n presetTag='';el('ff76SavePreset').disabled=true;el('ff76UsePreset').disabled=true;\n try{\n  await rpc('ff_report_preset_save',{p_title:title,p_sections:sections,p_trend:el('ff76Trend').value});\n  if(!auxCurrent(viewer,tag,request))return;\n  await refreshPresets(request);\n  if(auxCurrent(viewer,tag,request)&&presetTag===tag){el('ff76PresetList').value=title;el('ff76PresetStatus').textContent='حُفظ القالب'}\n }catch(e){if(auxCurrent(viewer,tag,request))el('ff76PresetStatus').textContent=e.message}\n};","el('ff76SavePreset').onclick=async()=>{\n const title=el('ff76PresetName').value.trim(),sections=selected().slice(),trend=el('ff76Trend').value,request=reportRequest,viewer=me(),tag=identity;\n if(!auxCurrent(viewer,tag,request)||presetTag!==tag)return;\n if(!title||!sections.length){el('ff76PresetStatus').textContent='أدخل اسم القالب واختر الأقسام';return}\n if(presets.some(p=>p.title===title)&&!confirm('تحديث القالب '+title+'؟'))return;\n if(!auxCurrent(viewer,tag,request)||presetTag!==tag)return;\n presetTag='';el('ff76SavePreset').disabled=true;el('ff76UsePreset').disabled=true;\n try{\n  await rpc('ff_report_preset_save',{p_title:title,p_sections:sections,p_trend:trend});\n  if(!auxCurrent(viewer,tag,request))return;\n  await refreshPresets(request);\n  if(!auxCurrent(viewer,tag,request))return;\n  const matches=presets.filter(p=>p.title===title);\n  if(presetTag!==tag||matches.length!==1||matches[0].trend!==trend||JSON.stringify(matches[0].sections)!==JSON.stringify(sections))throw Error('لم تطابق إعادة قراءة القالب الاختيارات المحفوظة؛ أعد إعداد التقرير للتحقق');\n  el('ff76PresetList').value=title;el('ff76PresetStatus').textContent='حُفظ القالب وتم التحقق منه';\n }catch(e){if(auxCurrent(viewer,tag,request)){presetTag='';el('ff76SavePreset').disabled=true;el('ff76UsePreset').disabled=true;el('ff76PresetStatus').textContent=e.message}}\n};"],[" try{await rpc('ff_a10_report_grant',{p_user:u,p_section:section,p_allowed:choice==='inherit'?null:choice==='true'});\n if(auxCurrent(who,tag,req)){await refreshGrants(req);if(auxCurrent(who,tag,req)&&grantTag===tag)el('ffA10GrantStatus').textContent='تم حفظ التفويض'}\n }catch(e){if(auxCurrent(who,tag,req))el('ffA10GrantStatus').textContent=e.message}"," try{\n  const expected=choice==='inherit'?null:choice==='true';\n  const ack=await rpc('ff_a10_report_grant',{p_user:u,p_section:section,p_allowed:expected});\n  if(!auxCurrent(who,tag,req))return;\n  if(ack!==true)throw Error('لم يؤكد الخادم حفظ التفويض؛ أعد إعداد التقرير للتحقق');\n  await refreshGrants(req);\n  if(!auxCurrent(who,tag,req))return;\n  const matching=(grantsData?.grants||[]).filter(g=>g.user_id===u&&g.section===section);\n  if(grantTag!==tag||!grantsData?.accounts?.some(x=>x.id===u)||(expected===null?matching.length!==0:matching.length!==1||matching[0].allowed!==expected))throw Error('إعادة قراءة التفويض لا تطابق المطلوب؛ أعد إعداد التقرير للتحقق');\n  el('ffA10GrantStatus').textContent='تم حفظ التفويض والتحقق منه';\n }catch(e){if(auxCurrent(who,tag,req)){grantTag='';el('ffA10GrantSave').disabled=true;el('ffA10GrantStatus').textContent=e.message}}\n"],["el('ff76SaveApproval').onclick=async()=>{if(!result||!allowed('approval')||result.role!=='manager'||el('ff76From').value!==el('ff76To').value||el('ff76Driver').value||partial())return;\nconst uid=me(),tag=identity;el('ff76SaveApproval').disabled=true;\ntry{const res=await rpc('ff76_report_approval_save',{p_day:el('ff76To').value,p_branch:el('ff76Branch').value||null,p_notes:el('ff76ManagerNotes').value,p_manager_name:el('ff76ManagerName').value});\nif(me()!==uid||tag!==identity)return;result.approval={...res,manager_notes:res.notes};el('ff76ManagerName').value=result.approval.manager_name||'';el('ff76ManagerNotes').value=result.approval.manager_notes||'';clearPDF();draw();el('ff76ApprovalStatus').textContent='تم توثيق اعتماد المدير وتاريخ حفظه.'+(reportContent['reports.approval_success']?' — '+reportContent['reports.approval_success']:'')}\ncatch(e){if(me()===uid&&tag===identity)el('ff76ApprovalStatus').textContent='فشل الاعتماد: '+e.message+(reportContent['reports.approval_error']?' — '+reportContent['reports.approval_error']:'')}finally{if(me()===uid&&tag===identity)el('ff76SaveApproval').disabled=false}};\n","// A mutation response is not proof of a saved report. Confirm the exact approved values in the existing scoped reader.\nfunction approvalAck(value,notes,name){\n return !!value&&value.approved===true&&typeof value.manager_name==='string'&&!!value.manager_name.trim()&&(!name.trim()||value.manager_name===name.trim())&&value.notes===notes&&reportTimeMicros(value.approved_at)!==null;\n}\nfunction approvalReadback(value,ack){\n return !!value&&value.manager_name===ack.manager_name&&value.manager_notes===ack.notes&&reportTimeMicros(ack.approved_at)!==null&&reportTimeMicros(value.approved_at)===reportTimeMicros(ack.approved_at);\n}\nel('ff76SaveApproval').onclick=async()=>{\n const button=el('ff76SaveApproval'),uid=me(),tag=identity,request=reportRequest,revision=pdfRevision;\n if(button.disabled||!auxCurrent(uid,tag,request)||!allowed('approval')||result.role!=='manager'||el('ff76From').value!==el('ff76To').value||el('ff76Driver').value||partial())return;\n const requested={...snapshotArgs},access=result.access_key,notes=el('ff76ManagerNotes').value,name=el('ff76ManagerName').value;\n const current=()=>auxCurrent(uid,tag,request)&&result.role==='manager'&&allowed('approval')&&result.access_key===access;\n button.disabled=true;el('ff76ApprovalStatus').textContent='جارٍ التحقق من التقرير وحفظ الاعتماد...';\n try{\n  await verifyExport(uid,tag,revision);if(!current()||el('ff76ManagerNotes').value!==notes||el('ff76ManagerName').value!==name)throw Error('تغيرت مسودة الاعتماد؛ أعد المحاولة بعد مراجعتها');\n  const res=await rpc('ff76_report_approval_save',{p_day:requested.p_to,p_branch:requested.p_branch,p_notes:notes,p_manager_name:name});\n  if(!current())return;\n  if(!approvalAck(res,notes,name))throw Error('لم يؤكد الخادم الاعتماد المطلوب');\n  const check=await rpc('ff_a10_reporting_center',requested);\n  if(!current())return;\n  if(!exactReportScope(check,requested)||check.role!=='manager'||check.access_key!==access||!check.available_sections.includes('approval')||!approvalReadback(check.approval,res))throw Error('لم تطابق إعادة قراءة الاعتماد النتيجة المطلوبة');\n  const edited=el('ff76ManagerNotes').value!==notes||el('ff76ManagerName').value!==name;\n  result=check;clearPDF();choices();draw();\n  if(!edited){el('ff76ManagerName').value=check.approval.manager_name;el('ff76ManagerNotes').value=check.approval.manager_notes}\n  el('ff76ApprovalStatus').textContent='تم توثيق اعتماد المدير وتاريخ حفظه بعد التحقق من إعادة القراءة.'+(edited?' توجد تعديلات جديدة غير محفوظة.':'')+(reportContent['reports.approval_success']?' — '+reportContent['reports.approval_success']:'');\n }catch(e){if(auxCurrent(uid,tag,request)){clear();el('ff76Status').textContent='تعذر تأكيد الاعتماد: '+(e.message||e)+'؛ أعد إعداد التقرير للتحقق قبل إعادة المحاولة.'}}\n finally{if(current())button.disabled=false}\n};\n"]]
 for before,after in reviewed_mutation_evidence:
  before,after=before.encode('utf-8'),after.encode('utf-8')
  assert before!=after and report_candidate.count(after)==1,'unexpected report mutation evidence delta'
  report_candidate=report_candidate.replace(after,before,1)
 reviewed_aux_lifecycle=[["el('ff76UsePreset').onclick=()=>{","clearAux();\nel('ff76UsePreset').onclick=()=>{"],[" if(!result||!preset)return;\n el('ff76Mode')"," if(!auxCurrent(me(),identity,reportRequest)||presetTag!==identity||!preset)return;\n el('ff76Mode')"],[" if(presets.some(p=>p.title===title)&&!confirm('تحديث القالب '+title+'؟'))return;\n try{\n  await rpc('ff_report_preset_save',{p_title:title,p_sections:sections,p_trend:el('ff76Trend').value});\n  if(request!==reportRequest||viewer!==me())return;\n  await refreshPresets(request);\n  if(request===reportRequest&&viewer===me()){el('ff76PresetList').value=title;el('ff76PresetStatus').textContent='حُفظ القالب'}\n }catch(e){if(request===reportRequest&&viewer===me())el('ff76PresetStatus').textContent=e.message}"," if(presets.some(p=>p.title===title)&&!confirm('تحديث القالب '+title+'؟'))return;\n if(!auxCurrent(viewer,tag,request)||presetTag!==tag)return;\n presetTag='';el('ff76SavePreset').disabled=true;el('ff76UsePreset').disabled=true;\n try{\n  await rpc('ff_report_preset_save',{p_title:title,p_sections:sections,p_trend:el('ff76Trend').value});\n  if(!auxCurrent(viewer,tag,request))return;\n  await refreshPresets(request);\n  if(auxCurrent(viewer,tag,request)&&presetTag===tag){el('ff76PresetList').value=title;el('ff76PresetStatus').textContent='حُفظ القالب'}\n }catch(e){if(auxCurrent(viewer,tag,request))el('ff76PresetStatus').textContent=e.message}"],[" const title=el('ff76PresetName').value.trim(),sections=selected(),request=reportRequest,viewer=me();\n if(!result||!title||!sections.length)"," const title=el('ff76PresetName').value.trim(),sections=selected(),request=reportRequest,viewer=me(),tag=identity;\n if(!auxCurrent(viewer,tag,request)||presetTag!==tag)return;\n if(!title||!sections.length)"],[" let presets=[];\nasync function refreshPresets(request){\n const viewer=me();\n try{\n  const rows=await rpc('ff_report_preset_list');\n  if(viewer!==me()||request!==reportRequest)return;\n  presets=rows||[];\n  options('ff76PresetList',presets,'title','title','اختر القالب');\n }catch(e){if(viewer===me()&&request===reportRequest)el('ff76PresetStatus').textContent=e.message}\n}","async function refreshPresets(request){\n const viewer=me(),tag=identity;if(!auxCurrent(viewer,tag,request))return;\n const seq=++presetSeq;presetTag='';el('ff76SavePreset').disabled=true;el('ff76UsePreset').disabled=true;\n try{\n  const rows=await rpc('ff_report_preset_list');\n  if(seq!==presetSeq||!auxCurrent(viewer,tag,request))return;\n  if(!Array.isArray(rows)||rows.some(p=>!p||typeof p.title!=='string'||!Array.isArray(p.sections)||!['daily','weekly','monthly'].includes(p.trend)))throw Error('تعذر التحقق من قوالب التقرير');\n  presets=rows;\n  options('ff76PresetList',presets,'title','title','اختر القالب');presetTag=tag;\n  el('ff76SavePreset').disabled=false;el('ff76UsePreset').disabled=false;\n }catch(e){if(seq===presetSeq&&auxCurrent(viewer,tag,request))el('ff76PresetStatus').textContent=e.message}\n}"],[" el('ffA10GrantUser').onchange=el('ffA10GrantSection').onchange=showGrant;el('ffA10GrantSave').onclick=async()=>{const who=me(),req=reportRequest;const u=el('ffA10GrantUser').value,section=el('ffA10GrantSection').value,choice=el('ffA10GrantAllowed').value;if(!u||!section||result?.role!=='manager')return;try{await rpc('ff_a10_report_grant',{p_user:u,p_section:section,p_allowed:choice==='inherit'?null:choice==='true'});if(who===me()&&req===reportRequest){await refreshGrants(req);el('ffA10GrantStatus').textContent='تم حفظ التفويض'}}catch(e){if(who===me()&&req===reportRequest)el('ffA10GrantStatus').textContent=e.message}};"," el('ffA10GrantUser').onchange=el('ffA10GrantSection').onchange=showGrant;\n el('ffA10GrantSave').onclick=async()=>{\n const who=me(),req=reportRequest,tag=identity;\n const u=el('ffA10GrantUser').value,section=el('ffA10GrantSection').value,choice=el('ffA10GrantAllowed').value;\n if(!auxCurrent(who,tag,req)||grantTag!==tag||result.role!=='manager'||!grantsData?.accounts?.some(x=>x.id===u)||!Object.hasOwn(headings,section)||!['inherit','true','false'].includes(choice))return;\n grantTag='';el('ffA10GrantSave').disabled=true;\n try{await rpc('ff_a10_report_grant',{p_user:u,p_section:section,p_allowed:choice==='inherit'?null:choice==='true'});\n if(auxCurrent(who,tag,req)){await refreshGrants(req);if(auxCurrent(who,tag,req)&&grantTag===tag)el('ffA10GrantStatus').textContent='تم حفظ التفويض'}\n }catch(e){if(auxCurrent(who,tag,req))el('ffA10GrantStatus').textContent=e.message}\n };"],["let grantsData=null;\n async function refreshGrants(request){const who=me();try{const value=await rpc('ff_a10_report_grants');if(request!==reportRequest||who!==me()||result?.role!=='manager')return;grantsData=value;options('ffA10GrantUser',value.accounts,'name','id','اختر حسابًا');options('ffA10GrantSection',Object.entries(headings).map(([id,name])=>({id,name})),'name','id','اختر قسمًا');showGrant()}catch(e){if(request===reportRequest&&who===me())el('ffA10GrantStatus').textContent=e.message}}"," async function refreshGrants(request){\n const who=me(),tag=identity;if(!auxCurrent(who,tag,request)||result.role!=='manager')return;\n const seq=++grantSeq;grantTag='';el('ffA10GrantSave').disabled=true;\n try{const value=await rpc('ff_a10_report_grants');\n if(seq!==grantSeq||!auxCurrent(who,tag,request)||result.role!=='manager')return;\n if(!value||!Array.isArray(value.accounts)||!Array.isArray(value.grants))throw Error('تعذر التحقق من بيانات التفويض');\n grantsData=value;options('ffA10GrantUser',value.accounts,'name','id','اختر حسابًا');options('ffA10GrantSection',Object.entries(headings).map(([id,name])=>({id,name})),'name','id','اختر قسمًا');grantTag=tag;el('ffA10GrantSave').disabled=false;showGrant()\n }catch(e){if(seq===grantSeq&&auxCurrent(who,tag,request))el('ffA10GrantStatus').textContent=e.message}\n }"],["function clear(){snapshotArgs=null;reportContent={};","function clearAux(){\n grantSeq++;presetSeq++;grantsData=null;presets=[];grantTag='';presetTag='';\n for(const [id,label] of [['ffA10GrantUser','اختر حسابًا'],['ffA10GrantSection','اختر قسمًا'],['ff76PresetList','اختر القالب']])el(id).replaceChildren(new Option(label,''));\n el('ffA10GrantAllowed').value='inherit';el('ff76PresetName').value='';\n el('ffA10GrantStatus').textContent='';el('ff76PresetStatus').textContent='';\n for(const id of ['ffA10GrantSave','ff76SavePreset','ff76UsePreset'])el(id).disabled=true;\n}\nfunction auxCurrent(who,tag,request){return !!result&&!!tag&&who===me()&&tag===identity&&request===reportRequest&&!!snapshotArgs&&JSON.stringify(args())===JSON.stringify(snapshotArgs)}\nfunction clear(){clearAux();snapshotArgs=null;reportContent={};"],["let reportRequest=0,pdfRevision=0,choiceInitialized=false,snapshotArgs=null,reportContent={};","let reportRequest=0,pdfRevision=0,choiceInitialized=false,snapshotArgs=null,reportContent={};\nlet grantsData=null,presets=[],grantTag='',presetTag='',grantSeq=0,presetSeq=0;"]]
 for before,after in reviewed_aux_lifecycle:
  before=before.encode('utf-8');after=after.encode('utf-8')
  assert before!=after and report_candidate.count(after)==1,'unexpected report auxiliary delta'
  report_candidate=report_candidate.replace(after,before,1)
 # F11 scope echo and recorded-time evidence: reverse this exact delta first.
 reviewed_scope_evidence=[["function authorized(uid,tag,revision){if(me()!==uid||identity!==tag||revision!==pdfRevision)throw Error('تغير الحساب أو التقرير')}","function authorized(uid,tag,revision){if(me()!==uid||identity!==tag||revision!==pdfRevision)throw Error('تغير الحساب أو التقرير');if(!snapshotArgs||JSON.stringify(args())!==JSON.stringify(snapshotArgs)){clear();el('ff76Status').textContent='تغيرت عوامل التصفية؛ أعد إعداد التقرير';throw Error('تغيرت عوامل التصفية؛ أعد إعداد التقرير')}}"],["const canonical=(v)=>Array.isArray(v)?v.map(canonical).sort((a,b)=>JSON.stringify(a).localeCompare(JSON.stringify(b))):v&&typeof v==='object'?Object.fromEntries(Object.keys(v).filter(k=>k!=='delivery_minutes'&&!(v.open_session&&(k==='last_checkout'||k==='work_hours'))).sort().map(k=>[k,canonical(v[k])])):v;\n if(details.some(k=>JSON.stringify(canonical(prior[k]))!==JSON.stringify(canonical(check[k]))))","const canonical=(v,group)=>Array.isArray(v)?v.map(x=>canonical(x,group)).sort((a,b)=>JSON.stringify(a).localeCompare(JSON.stringify(b))):v&&typeof v==='object'?Object.fromEntries(Object.keys(v).filter(k=>{\n  // Only live timers are allowed to age in a dated snapshot. A completed\n  // delivery duration or closed attendance measurement is a recorded fact.\n  if(group==='late_orders'&&k==='delivery_minutes'&&typeof v.status==='string'&&!['delivered','cancelled'].includes(v.status))return false;\n  if(group==='attendance'&&v.open_session===true&&v.actual_last_checkout===null&&(k==='last_checkout'||k==='work_hours'))return false;\n  return true;\n }).sort().map(k=>[k,canonical(v[k],group)])):v;\n if(details.some(k=>JSON.stringify(canonical(prior[k],k))!==JSON.stringify(canonical(check[k],k))))"],["if(!check||check.role!==prior.role||check.access_key!==prior.access_key||JSON.stringify(check.available_sections)!==JSON.stringify(prior.available_sections))","if(!exactReportScope(check,snapshotArgs)||check.role!==prior.role||check.access_key!==prior.access_key||JSON.stringify(check.available_sections)!==JSON.stringify(prior.available_sections))"],["const content=await window.ffContentStudio?.reportText(branch)||{};if(request!==reportRequest||me()!==viewer)return;reportContent=content;","const content=await window.ffContentStudio?.reportText(branch)||{};if(request!==reportRequest||me()!==viewer)return;if(JSON.stringify(args())!==JSON.stringify(requested))throw Error('تغيرت عوامل التصفية؛ أعد إعداد التقرير');reportContent=content;"],["if(!data?.totals||!Array.isArray(data.available_sections))throw Error('استجابة التقرير غير صالحة');","if(JSON.stringify(args())!==JSON.stringify(requested)||!exactReportScope(data,requested))throw Error('استجابة التقرير لا تطابق الفترة أو النطاق المطلوب');"],["async function load(){","// PostgreSQL timestamptz evidence preserves up to six fractional digits.\nfunction reportTimeMicros(value){\n if(typeof value!=='string')return null;\n const m=/^(\\d{4}-\\d{2}-\\d{2})T(\\d{2}:\\d{2}:\\d{2})(?:\\.(\\d{1,6}))?(Z|([+-])(\\d{2}):(\\d{2}))$/.exec(value);\n if(!m)return null;\n const local=m[1]+'T'+m[2],base=Date.parse(local+'Z');\n if(!Number.isFinite(base)||new Date(base).toISOString().slice(0,19)!==local)return null;\n const hours=Number(m[6]||0),minutes=Number(m[7]||0);\n if(hours>23||minutes>59)return null;\n const offset=(m[5]==='-'?-1:1)*(hours*60+minutes);\n return String(base-offset*60000)+':'+(m[3]||'').padEnd(6,'0');\n}\nfunction exactReportScope(data,requested){\n if(!data||typeof data!=='object'||!data.totals||typeof data.totals!=='object'||Array.isArray(data.totals)||data.from!==requested.p_from||data.to!==requested.p_to||typeof data.role!=='string'||!data.role||typeof data.access_key!=='string'||!data.access_key||!Array.isArray(data.available_sections)||!data.available_sections.length||new Set(data.available_sections).size!==data.available_sections.length||data.available_sections.some(k=>!Object.hasOwn(headings,k))||!data.filters||typeof data.filters!=='object')return false;\n // Source time and the partial-order marker are part of the report evidence.\n if(typeof data.scope!=='string'||!data.scope.trim()||reportTimeMicros(data.generated_at)===null||Array.isArray(data.filters))return false;\n const normal=x=>typeof x==='string'?(x.trim()||null):x;\n if(data.partial_order_filter!==['staff','area','item','status'].some(k=>normal(requested['p_'+k])!=null))return false;\n return ['branch','driver','staff','area','item','status'].every(k=>Object.hasOwn(data.filters,k)&&data.filters[k]===normal(requested['p_'+k]));\n}\nasync function load(){"]]
 for before,after in reviewed_scope_evidence:
  before=before.encode('utf-8');after=after.encode('utf-8')
  assert before!=after and report_candidate.count(after)==1,'unexpected report scope/evidence delta'
  report_candidate=report_candidate.replace(after,before,1)
 # F11 evidence integrity: reverse only the exact metric presentation changes.
 reviewed_metric_evidence=[["orders:Number(x.orders)})),'orders')","orders:x.orders})),'orders')"],["const fast=(r.drivers||[]).filter(x=>Number(x.delivered)>=2&&x.average_minutes!=null).sort((a,b)=>Number(a.average_minutes)-Number(b.average_minutes))[0];","const fast=(r.drivers||[]).filter(x=>metricNumber(x.delivered)>=2&&metricNumber(x.average_minutes)!==null&&metricNumber(x.average_minutes)>=0).sort((a,b)=>Number(a.average_minutes)-Number(b.average_minutes))[0];"],["  hours:(r.attendance||[]).filter(x=>x.driver_id===d.driver_id).reduce((a,x)=>a+Number(x.work_hours||0),0)\n })).filter(d=>d.delivered>=3&&Number(d.internal?.ratings)>=1&&d.hours>0&&d.average_minutes>0);","  hours:sumEvidence((r.attendance||[]).filter(x=>x.driver_id===d.driver_id).map(x=>x.work_hours))\n })).filter(d=>metricNumber(d.delivered)>=3&&metricNumber(d.internal?.ratings)>=1&&metricNumber(d.internal?.average_stars)>=1&&metricNumber(d.internal?.average_stars)<=5&&d.hours>0&&metricNumber(d.average_minutes)>0);"],[" const top=(r.drivers||[]).slice().sort((a,b)=>Number(b.delivered)-Number(a.delivered))[0];"," const top=(r.drivers||[]).filter(d=>metricNumber(d.delivered)>0).sort((a,b)=>Number(b.delivered)-Number(a.delivered))[0];"],["function recommendations(t){const n=[];if(Number(t.cancellation_rate||0)>10)n.push('تحليل أسباب الإلغاء المرتفعة ومعالجة المتكرر منها.');\nif(Number(t.late||0)>0)n.push('مراجعة الطلبات التي تجاوزت 60 دقيقة، خاصة ساعات الذروة.');\nif(Number(t.low_ratings||0)>0)n.push('متابعة التقييمات المنخفضة وتعليقاتها واتخاذ إجراء تصحيحي.');\nif(Number(t.free_delivery||0)>0)n.push('مراجعة حالات التوصيل المجاني مقابل العروض المعتمدة.');\nif(allowed('attendance')&&!(result.attendance||[]).length)n.push('تفعيل توثيق فترات الدوام لمعرفة ساعات العمل الصافية.');\nif(!n.length)n.push('لا تظهر مؤشرات استثنائية في القواعد الحالية؛ واصل المتابعة.');\nreturn n}","function recommendations(t){const n=[],rules=[\n [t.cancellation_rate,10,'تحليل أسباب الإلغاء المرتفعة ومعالجة المتكرر منها.'],\n [t.late,0,'مراجعة الطلبات التي تجاوزت 60 دقيقة، خاصة ساعات الذروة.'],\n [t.low_ratings,0,'متابعة التقييمات المنخفضة وتعليقاتها واتخاذ إجراء تصحيحي.'],\n [t.free_delivery,0,'مراجعة حالات التوصيل المجاني مقابل العروض المعتمدة.']\n ];let incomplete=false;\n for(const [raw,limit,message] of rules){const value=metricNumber(raw);if(value===null)incomplete=true;else if(value>limit)n.push(message);}\n if(allowed('attendance')&&!(result.attendance||[]).length)n.push('تفعيل توثيق فترات الدوام لمعرفة ساعات العمل الصافية.');\n if(incomplete)n.push('بعض المؤشرات غير مكتملة أو غير متاحة؛ لا يمكن الجزم بعدم وجود استثناءات.');\n if(!n.length)n.push('لا تظهر مؤشرات استثنائية في القواعد الحالية؛ واصل المتابعة.');\n return n}"],["function percentage(a,b){return b==null||Number(b)===0?'لا تتوفر مقارنة':(Number(a)>=Number(b)?'+':'')+fmt((Number(a)-Number(b))/Number(b)*100)+'%'}","function percentage(a,b){const x=metricNumber(a),y=metricNumber(b);if(x===null||y===null||y===0)return 'لا تتوفر مقارنة';const p=(x-y)/y*100;return Number.isFinite(p)?(p>=0?'+':'')+fmt(p)+'%':'لا تتوفر مقارنة'}"],["function barChart(rows,key){if(!rows.length)return '<p class=\"r-muted\">بيانات الرسم غير متوفرة.</p>';const max=Math.max(1,...rows.map(x=>Number(x[key]||0)));\nreturn '<div class=\"r-scroll\"><div class=\"r-bars\">'+rows.map(x=>'<div class=\"r-barcol\"><span>'+safe(fmt(x[key]))+'</span><div class=\"r-bar\" style=\"height:'+Math.max(2,Math.round(105*Number(x[key]||0)/max))+'px\"></div><span>'+safe(x.label)+'</span></div>').join('')+'</div></div>'}","function barChart(rows,key){if(!rows.length)return '<p class=\"r-muted\">بيانات الرسم غير متوفرة.</p>';const values=rows.map(x=>metricNumber(x[key])),max=Math.max(1,...values.filter(x=>x!==null&&x>0));\nreturn '<div class=\"r-scroll\"><div class=\"r-bars\">'+rows.map((x,i)=>{const n=values[i],height=n!==null&&n>0?Math.max(2,Math.round(105*n/max)):0;return '<div class=\"r-barcol\"><span>'+safe(fmt(n))+'</span><div class=\"r-bar\" style=\"height:'+height+'px'+(height===0?';visibility:hidden':'')+'\"></div><span>'+safe(x.label)+'</span></div>'}).join('')+'</div></div>'+(values.some(x=>x===null)?'<p class=\"r-muted\">— تعني قيمة غير متاحة أو مجموعة غير مكتملة، وليس صفرًا.</p>':'')+(values.some(x=>x!==null&&x<0)?'<p class=\"r-muted\">القيم السالبة معروضة رقميًا دون عمود موجب.</p>':'')}"],["function trend(){const groups=new Map();(result.days||[]).forEach(row=>{const name=el('ff76Trend').value==='monthly'?row.work_day.slice(0,7):el('ff76Trend').value==='weekly'?weekly(row.work_day):row.work_day;const x=groups.get(name)||{label:name,orders:0,net:0};x.orders+=Number(row.orders||0);x.net+=Number(row.net||0);groups.set(name,x)});return Array.from(groups.values()).sort((a,b)=>a.label.localeCompare(b.label))}","function trend(){const groups=new Map();(result.days||[]).forEach(row=>{const name=el('ff76Trend').value==='monthly'?row.work_day.slice(0,7):el('ff76Trend').value==='weekly'?weekly(row.work_day):row.work_day;const x=groups.get(name)||{label:name,orders:[],net:[]};x.orders.push(row.orders);x.net.push(row.net);groups.set(name,x)});return Array.from(groups.values(),x=>({label:x.label,orders:sumEvidence(x.orders),net:sumEvidence(x.net)})).sort((a,b)=>a.label.localeCompare(b.label))}"],["const fmt = value => value === null || value === undefined ? '—' : Number(value).toLocaleString('ar-YE',{maximumFractionDigits:2});\nconst cash = value => value === null || value === undefined ? '—' : fmt(value)+' ر.ي';","// A missing/invalid sample is not a measured zero. Accept decimal JSON strings as well as numbers.\nfunction metricNumber(value){\n if(typeof value==='string'&&/^[+-]?(?:\\d+(?:\\.\\d*)?|\\.\\d+)(?:[eE][+-]?\\d+)?$/.test(value.trim()))value=Number(value);\n return typeof value==='number'&&Number.isFinite(value)?value:null;\n}\nfunction sumEvidence(values){if(!values.length)return null;let total=0;for(const value of values){const n=metricNumber(value);if(n===null)return null;total+=n;}return Number.isFinite(total)?total:null;}\nconst fmt = value => {const n=metricNumber(value);return n===null?'—':n.toLocaleString('ar-YE',{maximumFractionDigits:2});};\nconst cash = value => metricNumber(value)===null?'—':fmt(value)+' ر.ي';"]]
 for before,after in reviewed_metric_evidence:
  before,after=before.encode('utf-8'),after.encode('utf-8')
  assert before!=after and report_candidate.count(after)==1,'unexpected F11 metric evidence delta'
  report_candidate=report_candidate.replace(after,before,1)
 # F11 source-drift fix: reverse only two reviewed changes before exact asset comparison.
 reviewed_report_drift=[[" const details=['customers','cancellations','free_delivery_orders','fastest','late_orders','invoice_review','low_ratings','internal_low_ratings','driver_feedback','cashier_coordination','complaints','grievances','staff_grievances','approval','settlements','finance_evidence','drivers','service_staff','internal_driver_ratings','attendance'];"," // Revalidate all rendered source groups, not only private row ownership.\n // Aggregate changes (including changed threshold counts) require a new report.\n const details=['from','to','scope','filters','partial_order_filter','totals','days','branch_rows','items','areas','offer_performance','hourly','comparison','phase_times','delay_bands','dispatch','dispatch_by_driver','assignment_review','additions','reservation_summary','customers','cancellations','free_delivery_orders','fastest','late_orders','invoice_review','low_ratings','internal_low_ratings','driver_feedback','cashier_coordination','complaints','grievances','staff_grievances','approval','settlements','finance_evidence','drivers','service_staff','internal_driver_ratings','attendance'];"],["تغيرت تفاصيل التقرير؛ أعد إعداده قبل التصدير أو المشاركة","تغيرت بيانات التقرير أو تفاصيله؛ أعد إعداده قبل التصدير أو المشاركة"]]
 for before,after in reviewed_report_drift:
  before,after=before.encode('utf-8'),after.encode('utf-8')
  assert report_candidate.count(after)==1, 'unexpected report source-drift delta'
  report_candidate=report_candidate.replace(after,before,1)
 pdf_before=b'function filterText(){'
 pdf_after="// One render lease across legacy and institutional reports; never let cleanup from one render remove another's layer.\nlet pdfRenderLease=false;\nfunction beginPdfRender(){if(pdfRenderLease)throw Error('يوجد تقرير PDF قيد الإنشاء؛ أعد المحاولة بعد انتهائه.');pdfRenderLease=true;}\nfunction endPdfRender(){pdfRenderLease=false;}\n// Shared PDF renderer: supplied authorized rows only, no data access.\nwindow.ff360ReportPDF=async function(rows,title,authorized){\n if(!Array.isArray(rows)||rows.length<2||rows.length>250||!Array.isArray(rows[0])||rows[0].length<2||rows[0].length>16||typeof title!=='string'||typeof authorized!=='function'||rows.some(row=>!Array.isArray(row)||row.length!==rows[0].length||row.some(x=>typeof x!=='string'||x.length>4000)))throw Error('بيانات PDF غير صالحة');\n const check=()=>{if(authorized()!==true)throw Error('تغير الحساب أو التقرير')};\n check();beginPdfRender();let staging;\n try{\n await pdfLibrary();check();\n const common=[],columns=[];\n for(let i=0;i<rows[0].length;i++)(rows.slice(1).every(row=>row[i]===rows[1][i])?common:columns).push(i);\n if(!columns.length)columns.push(common.pop());\n const el=(tag,value)=>{const node=document.createElement(tag);if(value!==undefined)node.textContent=value;return node;};\n staging=el('div');staging.dataset.ff360PdfLayer='staging';staging.setAttribute('aria-hidden','true');\n staging.style.cssText='position:fixed;inset:0;overflow:auto;background:#fff;z-index:2147483000;pointer-events:none';\n document.body.append(staging);let pdf,pageNo=0,index=1;\n  while(index<rows.length){\n   check();const page=el('div');page.dir='rtl';page.lang='ar';\n   page.style.cssText='width:1000px;max-width:none;box-sizing:border-box;padding:18px;background:#fff;color:#111;font:13px Tahoma,Arial,sans-serif;line-height:1.45;overflow-wrap:anywhere';\n   const header=el('header');header.style.cssText='border-bottom:3px solid #c51b30;padding-bottom:8px;margin-bottom:8px';\n   const brand=el('strong','FRESH FRIES 360');brand.style.cssText='color:#c51b30;font-size:15px';const heading=el('h1',title);heading.style.cssText='font-size:22px;margin:3px 0 5px';\n   header.append(brand,heading,el('div','نسخة تطويرية — لا اعتماد تجاري أو ترحيل تلقائي'));\n   const meta=el('div');meta.style.cssText='display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:4px 14px;margin-bottom:8px';\n   for(const j of common){const line=el('div');line.append(el('strong',rows[0][j]+': '),el('span',rows[1][j]||'—'));meta.append(line);}\n   const table=el('table');table.style.cssText='width:100%;table-layout:fixed;border-collapse:collapse;font-size:12px';\n   const th=el('thead'),tr=el('tr');for(const j of columns){const cell=el('th',rows[0][j]);cell.style.cssText='border:1px solid #999;padding:5px;background:#eee;text-align:right;overflow-wrap:anywhere';tr.append(cell);}th.append(tr);table.append(th);\n   const body=el('tbody');table.append(body);const footer=el('footer','صفحة '+String(++pageNo));footer.style.cssText='margin-top:8px;border-top:1px solid #ccc;color:#333;font-size:12px';\n   page.append(header,meta,table,footer);staging.replaceChildren(page);\n   const first=index;\n   while(index<rows.length){\n    const row=el('tr');for(const j of columns){const cell=el('td',rows[index][j]);cell.style.cssText='border:1px solid #bbb;padding:5px;vertical-align:top;overflow-wrap:anywhere';row.append(cell);}body.append(row);\n    if(page.getBoundingClientRect().height>650){row.remove();break;}index++;\n   }\n   if(index===first)throw Error('تعذر احتواء سطر التقرير دون اقتطاع');\n   let overlay;\n   try{\n    const worker=window.html2pdf().set({margin:8,image:{type:'jpeg',quality:.95},html2canvas:{scale:1.25,logging:false,windowWidth:1100,scrollX:0,scrollY:0,backgroundColor:'#fff'},jsPDF:{unit:'mm',format:'a4',orientation:'landscape'},pagebreak:{mode:[]}}).from(page);\n    await worker.toContainer();overlay=await worker.get('overlay');const container=await worker.get('container');overlay.dataset.ff360PdfLayer='render';\n    check();Object.assign(overlay.style,{opacity:'1',backgroundColor:'#fff',zIndex:'2147483001',overflow:'auto'});Object.assign(container.style,{position:'relative',left:'0',right:'auto',top:'0',margin:'0'});\n    const canvas=await worker.toCanvas().get('canvas');check();\n    if(canvas.width<1||canvas.height<1)throw Error('تعذر رسم التقرير');\n    const pixels=canvas.getContext('2d').getImageData(0,0,canvas.width,canvas.height).data;let ink=0;\n    for(let k=0;k<pixels.length;k+=32)if(pixels[k+3]>0&&Math.min(pixels[k],pixels[k+1],pixels[k+2])<180)ink++;\n    if(ink<100)throw Error('تعذر رسم محتوى التقرير؛ لم يُحفظ ملف فارغ.');\n    if(!pdf){pdf=await worker.toPdf().get('pdf');if(pdf.getNumberOfPages()!==1)throw Error('تعذر ضبط صفحة التقرير');}\n    else{\n     const width=pdf.internal.pageSize.getWidth()-16,height=canvas.height*width/canvas.width;\n     if(height>pdf.internal.pageSize.getHeight()-16)throw Error('تعذر ضبط صفحة التقرير دون اقتطاع');\n     pdf.addPage('a4','landscape');pdf.addImage(canvas.toDataURL('image/jpeg',.95),'JPEG',8,8,width,height);\n    }\n    check();\n   }finally{overlay?.remove();}\n  }\n  check();if(!pdf||pdf.getNumberOfPages()!==pageNo)throw Error('عدد صفحات PDF غير مطابق');\n  const blob=pdf.output('blob');\n  if(!(blob instanceof Blob)||blob.type!=='application/pdf'||blob.size<500||await blob.slice(0,4).text()!=='%PDF')throw Error('ملف PDF غير صالح');\n  check();return blob;\n }finally{staging?.remove();endPdfRender();}\n};\nwindow.addEventListener('ff-luxe-session-reset',()=>document.querySelectorAll('[data-ff360-pdf-layer]').forEach(x=>x.remove()));\nfunction filterText(){".encode('utf-8')
 assert report_candidate.count(pdf_after)==1
 report_candidate=report_candidate.replace(pdf_after,pdf_before,1)
 # F11: reverse only the reviewed legacy PDF lifecycle and preview guard changes.
 reviewed_pdf_lifecycle=[[" await verifyExport(uid,tag,revision);await pdfLibrary();authorized(uid,tag,revision);\n const content="," beginPdfRender();let staging,overlay;\n try{\n await verifyExport(uid,tag,revision);await pdfLibrary();authorized(uid,tag,revision);\n const content="],[" const staging=document.createElement('div');staging.dataset.ff76ExportLayer"," staging=document.createElement('div');staging.dataset.ff76ExportLayer"],[" let overlay;\n try{\n const worker=window.html2pdf().set({margin:8,filename:"," const worker=window.html2pdf().set({margin:8,filename:"],[" const canvas=await worker.toCanvas().get('canvas');\n const pixels="," const canvas=await worker.toCanvas().get('canvas');authorized(uid,tag,revision);\n const pixels="],[" authorized(uid,tag,revision);if(!(blob instanceof Blob)||blob.size<500)throw Error('ملف PDF غير صالح');\n pdf=blob;"," authorized(uid,tag,revision);if(!(blob instanceof Blob)||blob.type!=='application/pdf'||blob.size<500||await blob.slice(0,4).text()!=='%PDF')throw Error('ملف PDF غير صالح');\n authorized(uid,tag,revision);await verifyExport(uid,tag,revision);authorized(uid,tag,revision);\n pdf=blob;"],[" }finally{overlay?.remove();staging.remove()}})();"," }finally{overlay?.remove();staging?.remove();endPdfRender()}})();"],["await producePDF();authorized(uid,tag,revision);if(!pdfURL)","await producePDF();authorized(uid,tag,revision);await verifyExport(uid,tag,revision);authorized(uid,tag,revision);if(!pdfURL)"]]
 for before,after in reviewed_pdf_lifecycle:
  before,after=before.encode('utf-8'),after.encode('utf-8')
  assert report_candidate.count(after)==1
  report_candidate=report_candidate.replace(after,before,1)
 report_before="async function exportTable(format){".encode('utf-8')
 report_after="// Pure shared workbook renderer. Callers must supply already authorized rows; no data access.\nwindow.ff360ReportWorkbook=excelBlob;\nasync function exportTable(format){".encode('utf-8')
 assert report_candidate.count(report_after)==1
 report_candidate=report_candidate.replace(report_after,report_before,1)
 assert report_candidate==report_original,'unexpected report workbook asset delta'
 current_assets[report_asset]=hashlib.sha256(report_candidate).hexdigest()
 # F1: allow only the exact separately tested new OAuth module, not arbitrary assets.
 oauth_asset='scripts/ff360-google-oauth.mjs'
 oauth_bytes=(root/oauth_asset).read_bytes()
 assert hashlib.sha1(b'blob '+str(len(oauth_bytes)).encode()+b'\x00'+oauth_bytes).hexdigest()=='7ecf3b4e747990106f963a2bda14ed3eb8c7eedb'
 assert oauth_asset not in app_assets(base)
 del current_assets[oauth_asset]
 # F6: the executable QA fixture extracts the same scope helper as the browser test.
 # Pin both full blobs; retain equality of every other asset.
 fixture='scripts/luxe-static-ci.mjs'
 fixture_before=(base/fixture).read_bytes()
 fixture_after=(root/fixture).read_bytes()
 assert preview_blob(fixture_before)=='e1be785f9b0d4ebedee4402eb6fd6300b0ad9b2c'
 assert preview_blob(fixture_after)=='2c3ec36cb757c6d3447bbfdff370afd9052a1514'
 current_assets[fixture]=hashlib.sha256(fixture_before).hexdigest()
 # F7/D3: allow only the exact separately tested offline queue module (not loaded by index.html).
 queue_asset='scripts/ff360-offline-queue.mjs'
 queue_bytes=(root/queue_asset).read_bytes()
 assert hashlib.sha1(b'blob '+str(len(queue_bytes)).encode()+b'\x00'+queue_bytes).hexdigest()=='a12a6343cdb40bf34899a5b0f7d349db3d17ae29'
 assert queue_asset not in app_assets(base)
 assert b'ff360-offline-queue' not in (root/'index.html').read_bytes()
 del current_assets[queue_asset]
 # F7/D3: the offline sale panel; loaded only when FF_CONFIG.offline_sale===true, which the page does not set.
 sale_asset='scripts/ff360-offline-sale.mjs'
 sale_bytes=(root/sale_asset).read_bytes()
 assert hashlib.sha1(b'blob '+str(len(sale_bytes)).encode()+b'\x00'+sale_bytes).hexdigest()=='9d78d02bd6e031eec0078366503e61442f8f734a'
 assert sale_asset not in app_assets(base)
 index_text=(root/'index.html').read_text(encoding='utf-8')
 assert index_text.count('ff360-offline-sale')==1 and index_text.count('offline_sale')==2 and "if(window.FF_CONFIG.offline_sale===true)import('./scripts/ff360-offline-sale.mjs" in index_text
 del current_assets[sale_asset]
 # Opening that sale again without a network: loaded by offline.html only on a device a cashier prepared.
 start_asset='scripts/ff360-offline-start.mjs'
 start_bytes=(root/start_asset).read_bytes()
 assert hashlib.sha1(b'blob '+str(len(start_bytes)).encode()+b'\x00'+start_bytes).hexdigest()=='6f7d7351d38b19af2bd44d4175c1fa8098c1cca8'
 assert start_asset not in app_assets(base) and b'ff360-offline-start' not in (root/'index.html').read_bytes()
 del current_assets[start_asset]
 # A05: test-only changes approved in #364 and #365; pin both exact Git blobs.
 qa_asset='scripts/a05-edge-qa.mjs'
 qa_before=(base/qa_asset).read_bytes()
 qa_after=(root/qa_asset).read_bytes()
 assert hashlib.sha1(b'blob '+str(len(qa_before)).encode()+b'\x00'+qa_before).hexdigest()=='4c9fc3b597be3cd2e8ebaba8b408ade352230e12'
 assert hashlib.sha1(b'blob '+str(len(qa_after)).encode()+b'\x00'+qa_after).hexdigest()=='04c5d1449b87e3f94aabe5ee0df84513f64ea28f'
 assert b'a05-edge-qa' not in (root/'index.html').read_bytes()
 current_assets[qa_asset]=hashlib.sha256(qa_before).hexdigest()
 # F10 #368: the exact reviewed Worker boundary QA module is test-only.
 worker_qa_asset='scripts/ff360-worker-assets-qa.mjs'
 worker_qa_bytes=(root/worker_qa_asset).read_bytes()
 assert hashlib.sha1(b'blob '+str(len(worker_qa_bytes)).encode()+b'\x00'+worker_qa_bytes).hexdigest()=='d07bf01298797115defe30816d003adfe57d5297'
 assert worker_qa_asset not in app_assets(base)
 assert all(b'ff360-worker-assets-qa' not in (root/p).read_bytes() for p in ('index.html','offline.html','sw.js','manifest.webmanifest'))
 assert '!/'+worker_qa_asset not in (root/'.assetsignore').read_text().splitlines()
 del current_assets[worker_qa_asset]
 # S1 #352: the standalone MFA enrollment page's two modules are preparation only. Pin both exact
 # Git blobs; they are absent from the baseline, loaded by no runtime root and not published.
 for mfa_asset,mfa_blob in (('scripts/ff360-mfa.mjs','cd1d7b3fbf2e3315b50f8f832c855a2fdd92715c'),('scripts/ff360-mfa-page.mjs','7518e2c5b4a9d8fdfc84d21a4886450f24c430b6')):
  mfa_bytes=(root/mfa_asset).read_bytes()
  assert hashlib.sha1(b'blob '+str(len(mfa_bytes)).encode()+b'\x00'+mfa_bytes).hexdigest()==mfa_blob
  assert mfa_asset not in app_assets(base)
  assert '!/'+mfa_asset not in (root/'.assetsignore').read_text().splitlines()
  del current_assets[mfa_asset]
 assert all(b'ff360-mfa' not in (root/p).read_bytes() for p in ('index.html','offline.html','sw.js','manifest.webmanifest'))
 # D3: the generated thermal-print bundle (pos/print/build-runtime.mjs). Pin its exact Git blob; index.html
 # imports it lazily only inside the cashier Android shell, so normal pages render the same.
 thermal_asset='scripts/ff360-thermal-print.mjs'
 thermal_bytes=(root/thermal_asset).read_bytes()
 assert hashlib.sha1(b'blob '+str(len(thermal_bytes)).encode()+b'\x00'+thermal_bytes).hexdigest()=='1b8bbefe2950aab26829ca7fa9a73886da3bf702'
 assert thermal_asset not in app_assets(base)
 assert '!/'+thermal_asset in (root/'.assetsignore').read_text().splitlines()
 del current_assets[thermal_asset]
 # A05 D222 #407: allow only the exact separately tested schedule-display delta.
 branch_hours_asset='scripts/luxe-a05-branch-policy.js'
 branch_hours_before=(base/branch_hours_asset).read_bytes()
 branch_hours_after=(root/branch_hours_asset).read_bytes()
 assert preview_blob(branch_hours_before)=='d5e86639b7252ece31219cfe3d094872a6969cda'
 assert preview_blob(branch_hours_after)=='ffdd04a0e2c4770912a8e6c5114c526ef97afdd4'
 current_assets[branch_hours_asset]=hashlib.sha256(branch_hours_before).hexdigest()
 rewards_asset='scripts/luxe-one-time-rewards-20261123.js'
 rewards_before=(base/rewards_asset).read_bytes()
 assert preview_blob(rewards_before)=='d7861d34f90370b674890a171231ea2c5702c898'
 assert preview_blob((root/rewards_asset).read_bytes())=='4c5b2512a0bca0e595952a186eabd4d4c2f0959a'
 current_assets[rewards_asset]=hashlib.sha256(rewards_before).hexdigest()
 # F10: staff messages use the reviewed save-once helper; pin both full blobs.
 messages_asset='scripts/luxe-a11-communications.js'
 messages_before=(base/messages_asset).read_bytes()
 assert preview_blob(messages_before)=='dc355f32a33800f19a3b232f2584290d31252b89'
 assert preview_blob((root/messages_asset).read_bytes())=='89c9f20422bf2a894301b2178873a093b2cc9c5a'
 current_assets[messages_asset]=hashlib.sha256(messages_before).hexdigest()
 # F12: staff creation uses the shared no-answer message; pin both full blobs.
 staff_asset='scripts/luxe-collapsible-sections-manager-create-20261123.js'
 staff_before=(base/staff_asset).read_bytes()
 assert preview_blob(staff_before)=='f29914c9628ff02841e64befb125c8d219f28335'
 assert preview_blob((root/staff_asset).read_bytes())=='fea7480eba9b9d43395c384ea624fa37168d08fb'
 current_assets[staff_asset]=hashlib.sha256(staff_before).hexdigest()
 # Decision 267: the pinned courier's order carries the normal fee; pin both full blobs.
 pinned_asset='assets/ff-pinned-cairo-v38-37.js'
 pinned_before=(base/pinned_asset).read_bytes()
 assert preview_blob(pinned_before)=='628469146594dc795c40d6490c8f301c7ff7ce99'
 assert preview_blob((root/pinned_asset).read_bytes())=='2301f22b890de4b31217a6e7c6d190086fd77d2d'
 current_assets[pinned_asset]=hashlib.sha256(pinned_before).hexdigest()
 assert current_assets==app_assets(base),'unexpected external JS/CSS delta'
elif os.environ.get('P2_STEP04_REGRESSION')=='1':
 # STEP13: reverse only the exact form-label additions for the source guard.
 # Actual browser parity still renders the candidate, including new attributes.
 accessibility_delta=root/'docs/implementation/STEP13-accessibility-delta-20261126.json'
 if accessibility_delta.exists():
  accessibility=json.loads(accessibility_delta.read_text())
  assert accessibility['base_commit']=='a645e483db0075f1fac2402612ae2e9ef5297a11'
  assert len(accessibility['hunks'])==39
  for h in accessibility['hunks']:
   assert current_html.count(h['after'])==1,('unexpected STEP13 source delta',h['id'])
   current_html=current_html.replace(h['after'],h['before'],1)
 # STEP12: reverse only the exact reviewed security-only source deltas.
 # The fixture is absent in historical snapshots; in the current tree every
 # recorded hunk must match once. Do not normalize CSS or any other script.
 security_delta=root/'docs/implementation/STEP12-ui-source-delta-20261126.json'
 if security_delta.exists():
  delta=json.loads(security_delta.read_text())
  assert delta['base_commit']=='62d4ed9ca3b1533d75747cd48d3f64b8e6493d38'
  assert len(delta['hunks'])==15
  for h in delta['hunks']:
   assert h['before']!=h['after']
   assert current_html.count(h['after'])==1,('unexpected STEP12 source delta',h['new_line'])
   current_html=current_html.replace(h['after'],h['before'],1)
 # STEP04 intentionally changes exactly the shortcut construction and renderer,
 # plus the three cache-busting asset links. Prove every other byte of markup
 # and inline JavaScript stays identical to the closed P2 tree.
 start=current_html.index('// STEP04: central library')
 end=current_html.index('const mobileRoutes={',start)
 old_start=baseline_html.index("let scSig='';function drawShortcuts(){")
 old_end=baseline_html.index('const mobileRoutes={',old_start)
 current_html=current_html[:start]+baseline_html[old_start:old_end]+current_html[end:]
 for asset in ('scripts/luxe-a08-dashboard.js','scripts/luxe-dashboard-studio.js','styles/luxe-a08-dashboard.css'):
  current_html=current_html.replace('./'+asset+'?v=20261125-step04','./'+asset)
 # STEP05: only the explicitly audited tone lifecycle and asset URLs differ.
 current_start=current_html.index('let ff74Busy=false,ff74')
 current_end=current_html.index('let audioCtx=null,lastSoundAt=0',current_start)
 base_start=baseline_html.index('let ff74Busy=false,ff74')
 base_end=baseline_html.index('let audioCtx=null,lastSoundAt=0',base_start)
 current_html=current_html[:current_start]+baseline_html[base_start:base_end]+current_html[current_end:]
 current_html=current_html.replace('./scripts/luxe-a07-design.js?v=20261125-step05','./scripts/luxe-a07-design.js')
 current_html=current_html.replace('luxe-shared-photo-menu-20261123.js?v=20261125-step05','luxe-shared-photo-menu-20261123.js?v=20261125-a02-card-style')
 # STEP11: exact A11 cache-version change only.
 current_html=current_html.replace('luxe-a11-communications.js?v=20261126-step11','luxe-a11-communications.js?v=20261125-a11')
 # STEP10: exact asset cache-version deltas only; no visual guard relaxation.
 current_html=current_html.replace('luxe-a07-elements.js?v=20261125-step10','luxe-a07-elements.js?v=20261125-step07')
 current_html=current_html.replace('luxe-report-center-20261123.js?v=20261125-step10','luxe-report-center-20261123.js?v=20261125-step06')
 current_html=current_html.replace('luxe-content-studio.js?v=20261125-step10','luxe-content-studio.js?v=20261125-step08')
 current_html=current_html.replace('./scripts/luxe-content-studio.js?v=20261125-step06','./scripts/luxe-content-studio.js')
 current_html=current_html.replace('luxe-report-center-20261123.js?v=20261125-step06','luxe-report-center-20261123.js?v=20261125-a10')
 current_html=current_html.replace("function toast(s){$('toast').textContent=window.ffContentStudio?.decorateMessage(s)??s;","function toast(s){$('toast').textContent=s;")
 current_html=current_html.replace("toastEl.innerHTML=`${icon('bell')}<span>${h(window.ffContentStudio?.decorateMessage(message)??message)}</span>`;","toastEl.innerHTML=`${icon('bell')}<span>${h(message)}</span>`;")
 # STEP07: only delegation asset versions change in index; actual visual comparisons stay strict.
 current_html=current_html.replace('./scripts/luxe-content-delegation.js?v=20261125-step07','./scripts/luxe-content-delegation.js?v=20261125-a09-denial')
 current_html=current_html.replace('./scripts/luxe-a07-elements.js?v=20261125-step07','./scripts/luxe-a07-elements.js')
 current_html=current_html.replace('./scripts/luxe-dashboard-studio.js?v=20261125-step08','./scripts/luxe-dashboard-studio.js')
 current_html=current_html.replace('./scripts/luxe-content-studio.js?v=20261125-step08','./scripts/luxe-content-studio.js')
 current_html=current_html.replace('./styles/luxe-dashboard-studio.css?v=20261125-step08','./styles/luxe-dashboard-studio.css')
 # STEP09: permit only the exact reviewed positional-courier parser correction.
 # This normalization is for the source equality guard only; real browser
 # rendering below still uses the unmodified candidate and pinned baseline.
 parser_before="  if(!meta.driver&&meta.phone&&meta.area&&meta.fee!==undefined&&!/^(?:بدون|زياده|اضافه|تواصل|يرجي|ارجو|لا\\s|مع\\s)/u.test(text)){\n   // Positional driver line is only inferred once; explicitly marked notes always stay notes.\n   meta.driver=raw;details.push({line,kind:'driver',raw,value:raw});continue;\n  }"
 parser_after="  if(!meta.driver&&meta.phone&&meta.area&&meta.fee!==undefined){\n   // A free-text note after the fee is not automatically a driver name.\n   // Infer only an exact registered name or an unambiguous first name; the explicit driver label remains available.\n   const roster=typeof data!=='undefined'&&Array.isArray(data?.drivers)?data.drivers:[];\n   const candidates=roster.filter(d=>d?.name&&d.active!==false);\n   const exact=candidates.filter(d=>norm(d.name)===text);\n   const matches=exact.length?exact:candidates.filter(d=>norm(d.name).split(' ')[0]===text);\n   if(matches.length>1){fail(raw,line,'اسم الموصل ملتبس؛ اكتب الاسم الكامل المميز');continue;}\n   if(matches.length===1){meta.driver=raw;details.push({line,kind:'driver',raw,value:raw});continue;}\n  }"
 assert baseline_html.count(parser_before)==1,'missing pinned STEP09 parser block'
 assert current_html.count(parser_after)==1,'unexpected STEP09 parser implementation'
 current_html=current_html.replace(parser_after,parser_before,1)
 assert current_html==baseline_html,'unexpected markup/script delta beyond STEP04–STEP12 audited hooks'
else:
 assert current_html==baseline_html,'non-CSS application markup or script changed'
changed={str(f.relative_to(base)) for f in list((base/'scripts').glob('*.js'))+list((base/'assets').glob('*.js')) if f.read_bytes()!=(root/f.relative_to(base)).read_bytes()}
step03_scripts={'scripts/luxe-a07-elements.js','scripts/luxe-a07-design.js','scripts/luxe-dashboard-studio.js','scripts/luxe-content-studio.js'}
if os.environ.get('P2_FF360_REGRESSION')=='1':
 # The exact bytes were reverse-normalized and compared above. This secondary
 # inventory must contain exactly the three byte-verified assets, never a wildcard.
 assert changed=={asset,report_asset,preview_asset,branch_hours_asset,rewards_asset,messages_asset,staff_asset,pinned_asset},changed
elif os.environ.get('P2_STEP04_REGRESSION')=='1':
 # No unrelated scripts changed; keep all visual/focus/pixel comparisons intact.
 assert changed==step03_scripts|{'scripts/luxe-a08-dashboard.js','scripts/luxe-shared-photo-menu-20261123.js','scripts/luxe-report-center-20261123.js','scripts/luxe-content-delegation.js','scripts/luxe-a11-communications.js'},changed
elif os.environ.get('P2_STEP03_REGRESSION')=='1':
 assert changed==step03_scripts,changed
else:
 assert not changed,changed
assert len(report['removed'])>=25
assert sum(report['token_replacements'].values())>=341
fixture=next(ast.literal_eval(n.value) for n in ast.parse((root/'scripts/a07-design-qa.py').read_text()).body if isinstance(n,ast.Assign) and any(isinstance(t,ast.Name) and t.id=='fixture' for t in n.targets))
fixture=fixture.replace('new Date().toISOString()',"'2026-11-25T03:00:00Z'")
class Handler(SimpleHTTPRequestHandler):
 def log_message(self,*args):pass
def serve(path):
 server=ThreadingHTTPServer(('127.0.0.1',0),partial(Handler,directory=path))
 Thread(target=server.serve_forever,daemon=True).start()
 return server,'http://127.0.0.1:'+str(server.server_port)+'/'
old_server,old_origin=serve(base)
new_server,new_origin=serve(root)
roles=('manager','supervisor','customer_service','cashier','driver','assembly','burger_kitchen')
widths=(320,360,390,430,768,1024,1440)
themes=('classic','dark','contrast')
# Real CSSOM inventory (including runtime injected sheets). Exact selector and at-rule
# matches; normalize P2 token fallbacks to original literal values before comparing.
inventory="""()=>{const rows=[],sheets=[],inaccessible=[];
 const norm=v=>v.replace(/var\\(--ff-p2-[a-z-0-9]+,\\s*([^)]*)\\)/g,'$1');
 const walk=(list,source,scope='')=>{for(const r of list){
 if(r.selectorText&&r.style){for(const p of r.style){if(p.startsWith('--ff-p2-'))continue;rows.push({source,scope,selector:r.selectorText,property:p,value:norm(r.style.getPropertyValue(p)),priority:r.style.getPropertyPriority(p)})}}
 else if(r.cssRules)walk(r.cssRules,source,scope+' / '+(r.conditionText||r.name||r.constructor.name));}};
 for(const [i,s] of [...document.styleSheets].entries()){
 const source=s.ownerNode?.id||s.ownerNode?.getAttribute('href')||'inline-'+i;
 try{sheets.push({order:i,source,topRules:s.cssRules.length});walk(s.cssRules,source)}catch(e){inaccessible.push({source,error:e.message})}}
 const seen=new Map(),duplicates=[],overrides=[];
 for(const r of rows){const k=[r.scope,r.selector,r.property].join('|'),p=seen.get(k);if(p)(p.value===r.value&&p.priority===r.priority?duplicates:overrides).push({previous:p,current:r});seen.set(k,r)}
 return {sheets,inaccessible,declarations:rows.length,important:rows.filter(r=>r.priority==='important').length,duplicates,overrides};
}"""
# Sample each shared component plus actual operational order/status classes; do not
# put test elements inside order queues where polling might mutate them.
probe="""()=>{let host=document.getElementById('p2-probe');
 if(!host){host=document.createElement('section');host.id='p2-probe';host.setAttribute('aria-label','Synthetic component test');host.style.cssText='position:fixed;inset-inline:4px;top:4px;z-index:2147483600;max-height:80vh;overflow:auto;padding:8px;background:var(--ffb-surface);color:var(--ffb-ink);isolation:isolate;contain:paint;transform:translateZ(0)';host.innerHTML=`
 <div class="card" data-p2="card"><h3>اختبار المكونات</h3><div class="sectionbar" data-p2="section"><h2>القسم</h2><button class="primary" data-p2="primary">حفظ</button></div>
 <div class="actions" data-p2="actions"><button data-p2="button">إجراء</button><button class="dark" data-p2="dark">داكن</button><button class="good" data-p2="good">تأكيد</button><button class="outline" data-p2="outline">رجوع</button><button disabled data-p2="disabled">معطل</button></div>
 <label for="p2-field">الاسم</label><input id="p2-field" data-p2="field" value="طلب تجريبي"><label for="p2-select">الفرع</label><select id="p2-select" data-p2="select"><option>القاهرة</option></select><label for="p2-text">ملاحظة</label><textarea id="p2-text" data-p2="textarea">ملاحظة</textarea>
 <div class="ffb-order-tabs" data-p2="tabs"><button>طلب</button><button>إضافة</button></div><div class="stat" data-p2="stat"><strong>42</strong></div><div class="warning" data-p2="warning">تحذير</div><div class="note" data-p2="note">ملاحظة</div><div class="statusbar" data-p2="status">الحالة</div>
 <span class="tag ready" data-p2="ready">جاهز</span><span class="tag busy" data-p2="busy">مشغول</span><span class="tag offline" data-p2="offline">غير متصل</span><span class="ff60-live-countdown" data-p2="timer">03:00</span><span class="pill" data-p2="pill">3</span><div class="addition-card" data-p2="addition">إضافة</div><div class="addition-card invoiced" data-p2="invoiced">تمت الفوترة</div><div class="empty" data-p2="empty">لا توجد نتائج</div><div class="hidden" data-p2="hidden">لا يظهر</div></div>`;
 document.body.append(host);}
 const keys=['display','visibility','opacity','color','background-color','background-image','border-top-color','border-top-width','border-top-left-radius','box-shadow','font-family','font-size','font-weight','line-height','padding-top','padding-right','padding-bottom','padding-left','margin-top','margin-bottom','gap','min-height','cursor','text-align','white-space','direction','font-variant-numeric'];
 const sample=e=>{const s=getComputedStyle(e);return Object.fromEntries(keys.map(k=>[k,s.getPropertyValue(k)]))};
 const values=Object.fromEntries([...host.querySelectorAll('[data-p2]')].map(e=>[e.dataset.p2,sample(e)]));
 for(const sel of ['#ffx-sidebar','#ffx-topbar','#ffx-mobile-nav','#ffA06SpecialNav','#ffx-dashboard','#cashierView','#driverView','#serviceOnly','#ffV12AssemblyWorkspace','#ffBurgerKitchenWorkspace','#ffStudio','#ffA06CentralNav','#ffEditDialog','#loginOverlay','.ffx-hero','.ffx-kpi','.ffx-side-link','.ffx-panel']){
 const e=document.querySelector(sel);if(e)values[sel]=sample(e);}
 return values;
}"""
def compare(a,b,label):
 assert a.keys()==b.keys(),(label,'element coverage',sorted(a.keys()^b.keys()))
 diff=[(k,p,a[k][p],b[k][p]) for k in a for p in a[k] if a[k][p]!=b[k][p]]
 assert not diff,(label,diff[:35])
def setup(browser,origin,role,width=390):
 c=browser.new_context(viewport={'width':width,'height':850},service_workers='block',reduced_motion='reduce',locale='ar')
 c.route('**/*',lambda r:r.continue_() if r.request.url.startswith(origin) else r.abort())
 p=c.new_page()
 # Synchronize the wall clock in both browser contexts. The real timers still run.
 p.clock.set_fixed_time(datetime(2026,11,25,3,0,0,tzinfo=timezone.utc))
 p.goto(origin,wait_until='load');p.evaluate(fixture,role)
 p.wait_for_function('()=>!!window.ffA07Design&&!!window.ffDashboardStudio')
 if role=='assembly':p.locator('#ffV12Toggle').click()
 # The special-role bar is populated by the A06 asynchronous scope refresh.
 # Require readiness independently in both trees; never hide a failing bar to compare.
 if role in ('assembly','burger_kitchen'):
  p.wait_for_function("()=>{const n=document.getElementById('ffA06SpecialNav');return n&&!n.hidden&&n.querySelectorAll('button').length>=5&&(getComputedStyle(n).display!=='none')===matchMedia('(max-width: 850px)').matches}",timeout=10000)
 if role in ('driver','cashier','customer_service') and width<=850:
  key={'driver':'attendance','cashier':'cashier','customer_service':'new'}[role]
  p.locator('#ffx-mobile-nav button[data-key="'+key+'"]').click()
 # These accounts now open on their own work (ux_daily). The general dashboard is one
 # menu entry away; open it in both trees so every shared component is still compared.
 if role in ('driver','cashier','customer_service','supervisor'):
  p.locator('#ffx-nav [data-key="home"]').first.evaluate('e=>e.click()')
  # Opening a screen scrolls the page a moment later; measure and photograph only after it rests at the top.
  p.evaluate("""async()=>{for(let still=0;still<20;){scrollTo(0,0);await new Promise(r=>setTimeout(r,25));still=scrollY===0?still+1:0}}""")
 return c,p
rows=[]
with sync_playwright() as pw:
 # Deterministic software rasterization for both pinned trees. Keep exact RGB comparison.
 browser=pw.chromium.launch(**({'channel':'chrome'} if os.environ.get('P2_CURRENT_CHROME')=='1' else {}),args=['--disable-gpu','--disable-lcd-text','--disable-font-subpixel-positioning','--force-color-profile=srgb'])
 for role in roles:
  oc,old=setup(browser,old_origin,role);nc,new=setup(browser,new_origin,role)
  if True:
   a=old.evaluate(inventory);b=new.evaluate(inventory)
   for label,value in [('before',a),('after',b)]:
    for entry in value['overrides']:
     r=entry['current']; prev=entry['previous']
     key=(r['selector']+' '+r['source']+' '+prev['source']).lower()
     if r['scope']: category='conditional media/supports cascade'
     elif any(x in key for x in ('hidden','visibility','disabled','active','status','locked','readonly','focus','hover','modal','drawer','nav')): category='interactive state, navigation or visibility cascade'
     elif any(x in key for x in ('theme','dark','contrast','compact','ffb','luxe','brand','design')): category='brand, theme or component layer precedence'
     else: category='legacy ordered cascade; removal not demonstrated safe'
     entry['disposition']=category+'; retained unchanged; compared computed styles and workspace rendering.'
    (out/('css-'+role+'-'+label+'.json')).write_text(json.dumps(value,ensure_ascii=False,indent=2))
   print('CSSOM before/after:',role,[(len(x['sheets']),len(x['duplicates']),len(x['overrides']),x['important']) for x in (a,b)],flush=True)
  for width in widths:
   for p in (old,new):p.set_viewport_size({'width':width,'height':850})
   for theme in themes:
    for p in (old,new):
     p.evaluate("""t=>{document.body.classList.remove('ffx-dark','ffx-contrast','ffx-compact');if(t!=='classic')document.body.classList.add('ffx-'+t);document.body.classList.toggle('ffx-compact',t==='contrast')}""",theme)
    for p in (old,new):
     if role in ('assembly','burger_kitchen'):
      p.wait_for_function("w=>{const n=document.getElementById('ffA06SpecialNav');return n&&!n.hidden&&n.querySelectorAll('button').length>=5&&(getComputedStyle(n).display!=='none')===matchMedia('(max-width: 850px)').matches}",arg=width,timeout=10000)
     p.evaluate("()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))")
    a=old.evaluate(probe);b=new.evaluate(probe)
    compare(a,b,(role,width,theme))
    assert b['hidden']['display']=='none'
    assert b['primary']['cursor']=='pointer'
    assert b['disabled']['cursor']=='not-allowed'
    # Real keyboard focus on the labelled field.
    for p in (old,new):p.locator('#p2-field').focus()
    focus="""()=>{const s=getComputedStyle(document.activeElement);return [document.activeElement.id,s.outlineStyle,s.outlineWidth,s.outlineColor,s.borderTopColor]}"""
    assert old.evaluate(focus)==new.evaluate(focus),(role,width,theme,'focus parity')
    for p in (old,new):
     p.locator('#p2-field').blur()
     # Focus on a mobile workspace may scroll either the page or the overflow probe.
     # Normalize both scroll positions before capturing the same viewport region.
     p.evaluate("""async()=>{window.scrollTo(0,0);const h=document.getElementById('p2-probe');h.scrollTop=0;h.scrollLeft=0;await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)));}""")
    if width in (390,1440) and theme in ('classic','dark'):
     # Stable component panel image comparison; the synthetic panel uses its own paint layer to avoid blending with unrelated workspace pixels. Actual workspace images recorded separately.
     paths=[out/f'{role}-{width}-{theme}-{side}-components.png' for side in ('before','after')]
     for attempt in range(1,4):
      fresh=[]
      for origin,path in zip((old_origin,new_origin),paths):
       context,p=setup(browser,origin,role,width)
       fresh.append(context)
       p.evaluate("""t=>{document.body.classList.remove('ffx-dark','ffx-contrast','ffx-compact');if(t!=='classic')document.body.classList.add('ffx-'+t);document.body.classList.toggle('ffx-compact',t==='contrast')}""",theme)
       p.evaluate(probe)
       p.evaluate("()=>document.fonts.ready")
       p.evaluate("()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))")
       rect=p.locator('#p2-probe').bounding_box()
       assert rect and rect['y']>=0 and rect['y']+rect['height']<=850,(role,width,theme,rect)
       # Clip a viewport screenshot in memory rather than locator screenshot,
       # which may itself scroll the document to bring the fixed element into view.
       from io import BytesIO
       shot=Image.open(BytesIO(p.screenshot(animations='disabled')))
       x,y,w,h=(round(rect[k]) for k in ('x','y','width','height'))
       shot.crop((x,y,x+w,y+h)).save(path)
      for context in fresh:context.close()
      im1,im2=[Image.open(path).convert('RGB') for path in paths]
      assert im1.size==im2.size,(role,width,theme,'panel geometry',im1.size,im2.size)
      difference=ImageChops.difference(im1,im2)
      bounds=difference.getbbox()
      if bounds is None:break
      count=sum(1 for pixel in difference.getdata() if any(pixel))
      extrema=difference.getextrema()
      stem=f'{role}-{width}-{theme}-attempt-{attempt}'
      difference.save(out/f'{stem}-pixel-difference.png')
      im1.save(out/f'{stem}-before.png');im2.save(out/f'{stem}-after.png')
      print('PIXEL DIAGNOSTIC',role,width,theme,bounds,'channel extrema',extrema,'changed pixels',count,'attempt',attempt,flush=True)
      # Never accept an approximate image. Retry only the previously observed
      # renderer rounding jitter (one channel level, <=100 pixels), preserving
      # every failed image. A substantive or persistent difference fails.
      if any(v[1]>1 for v in extrema) or count>100:break
      for p in (old,new):p.evaluate("()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))")
      compare(old.evaluate(probe),new.evaluate(probe),(role,width,theme,'recapture'))
     assert bounds is None,(role,width,theme,'component pixels differ',bounds)
    for p in (old,new):p.locator('#p2-probe').evaluate('e=>e.remove()')
    if width in (390,1440) and theme in ('classic','dark'):
     old.screenshot(path=out/f'{role}-{width}-{theme}-before-workspace.png',animations='disabled')
     new.screenshot(path=out/f'{role}-{width}-{theme}-after-workspace.png',animations='disabled')
    rows.append({'role':role,'width':width,'theme':theme,'computed_elements':len(b),'status':'PASS'})
  print('PASS P2',role,len(widths)*len(themes),'width/theme combinations',flush=True)
  oc.close();nc.close()
 browser.close()
old_server.shutdown();new_server.shutdown()
(out/'results.json').write_text(json.dumps(rows,indent=2))
assert len(rows)==147
print('PASS P2 147 role/width/theme comparisons, component image equality, focus and visibility, unchanged markup and scripts outside the explicitly tested STEP03 editor delta',flush=True)
