import postgres from "npm:postgres@3.4.5";

const db=postgres(Deno.env.get("SUPABASE_DB_URL")!,{max:1,prepare:false,idle_timeout:10,connect_timeout:5});
import {createSyncHandler} from './handler.mjs';
Deno.serve(createSyncHandler(db));
