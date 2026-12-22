import {spawn} from 'node:child_process';
import {createInterface} from 'node:readline';
const proc = spawn('codex.exe',['app-server','--listen','stdio://'],{stdio:['pipe','pipe','inherit'],windowsHide:true});
const timer=setTimeout(()=>{proc.kill();process.exitCode=1},20000);
const send=(method,params,id)=>proc.stdin.write(JSON.stringify({method,params,id})+'\n');
send('initialize',{clientInfo:{name:'doc_dev_check',version:'0.1'}},1);
let n=0;
for await(const line of createInterface({input:proc.stdout})){
 const {id,result,error}=JSON.parse(line);
 if(error){console.error(error);break}
 if(id===1){
  send('initialized',{});
  for(const [i,method] of ['hooks/list','skills/list'].entries())send(method,{cwds:[process.cwd()]},2+i);
 }
 if(id===2||id===3){
  for(const row of result.data){
   const matches=id===2?row.hooks.filter(h=>h.command?.includes('doc-dev')):row.skills.filter(s=>s.name==='doc-dev');
   console.log(JSON.stringify({id,matches,errors:row.errors?.filter(e=>JSON.stringify(e).includes('doc-dev'))}));
   if(matches.length!==1 || !matches[0].enabled)process.exitCode=1;
   else if(id===2 && !['trusted','managed'].includes(matches[0].trustStatus))process.exitCode=2;
  }
  if(++n===2)break;
 }
}
clearTimeout(timer);
proc.kill();
if(n!==2)process.exitCode=1;
