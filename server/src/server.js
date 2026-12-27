import http from "node:http";
import { randomUUID } from "node:crypto";
const MAX_BODY_BYTES=16*1024;
function sendJSON(res,status,payload){const body=JSON.stringify(payload);res.writeHead(status,{"content-type":"application/json; charset=utf-8","content-length":Buffer.byteLength(body),"cache-control":"no-store","x-content-type-options":"nosniff","referrer-policy":"no-referrer"});res.end(body);}
async function readJSON(req){let size=0;const chunks=[];for await(const chunk of req){size+=chunk.length;if(size>MAX_BODY_BYTES){const e=new Error("too large");e.statusCode=413;throw e;}chunks.push(chunk);}if(!size)return {};try{return JSON.parse(Buffer.concat(chunks).toString("utf8"));}catch{const e=new Error("bad json");e.statusCode=400;throw e;}}
export function createServer({configRevision="dev"}={}){return http.createServer(async(req,res)=>{const requestId=randomUUID();try{const url=new URL(req.url??"/","http://localhost");
 if(req.method==="GET"&&url.pathname==="/healthz")return sendJSON(res,200,{status:"ok",requestId});
 if(req.method==="GET"&&url.pathname==="/v1/config")return sendJSON(res,200,{revision:configRevision,playback:{automaticRetry:true,maxResolveAttempts:2},features:{cloudLibrarySync:false,subscriptions:false}});
 if(req.method==="POST"&&url.pathname==="/v1/telemetry/playback"){const event=await readJSON(req);const allowed=new Set(["resolve_started","resolve_failed","first_audio","playback_failed"]);if(typeof event.type!=="string"||!allowed.has(event.type))return sendJSON(res,422,{error:"unsupported_event_type",requestId});const ms=Number(event.durationMs);if(event.durationMs!==undefined&&(!Number.isFinite(ms)||ms<0||ms>600000))return sendJSON(res,422,{error:"invalid_duration",requestId});return sendJSON(res,202,{accepted:true,requestId});}
 if(req.method!=="GET"&&req.method!=="POST"){res.setHeader("allow","GET, POST");return sendJSON(res,405,{error:"method_not_allowed",requestId});}
 return sendJSON(res,404,{error:"not_found",requestId});
 }catch(e){return sendJSON(res,e.statusCode??500,{error:e.statusCode===413?"payload_too_large":e.statusCode===400?"malformed_json":"internal_error",requestId});}});}
if(process.argv[1]&&import.meta.url===new URL(process.argv[1],"file:").href){const port=Number(process.env.PORT??8787);createServer({configRevision:process.env.CONFIG_REVISION??"local"}).listen(port,"127.0.0.1",()=>process.stdout.write("Soda Commercial API listening on 127.0.0.1:"+port+"\n"));}
