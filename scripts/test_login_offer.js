// Execute the production QML controller functions in a synthetic state context.
// These tests exercise lifecycle transitions, not native Qt IPC or web events.
'use strict';
const assert = require('node:assert/strict');
const {test} = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const src = fs.readFileSync(path.join(__dirname, '../qml/LoginSaveOffer.qml'), 'utf8');
function fn(name) {
    const start=src.indexOf('    function '+name+'(');
    const end=src.indexOf('\n    }',start);
    assert.ok(start>=0&&end>start,'missing production function '+name);
    return new Function('env','args','with(env){return ('+src.slice(start,end+6).trim()+')(...args)}');
}
const origin='https://fixture.test';
const now=Date.now();
function setup() {
    const e={candidate:{documentId:'old',origin,main:true,submitted:now-5000,username:'fixture',password:'old-fixture'},
        busy:false,saving:false,prompt:{visible:false},view:{loading:false},
        formNavigation:true,successfulLoad:true,fullLoadStarted:true,
        positiveSince:now-2000,positiveProbes:2,
        captureEnabled:true,contextAllowed:true,scopeToken:'token',topOrigin:origin,
        currentOrigin:()=>origin,pageSurface:{tabState:{profile_id:'p',container_id:'c'},tabId:'tab'},
        handoffMain:null,handoffUntil:0,classification:'',revision:'',message:'',lastEvidenceTrace:'',
        documents:{},handoffTimer:{restart(){},stop(){}},
        app:{originForUrl:url=>url},WebEngineNavigationRequest:{FormSubmittedNavigation:1,RedirectNavigation:2,OtherNavigation:3,LinkClickedNavigation:4},
        expiry:{restart(){}},chooser:{visible:false},choice:null,Qt:{callLater(){}},arm(){},trace(){},
        matches:()=>true,classified:false,cleared:false};
    e.clear=()=>{e.cleared=true;e.candidate=null};
    e.classify=()=>e.classified=true;
    e.receive=(...args)=>call('receive',e,...args);
    e.forgetHandoff=()=>call('forgetHandoff',e);
    e.rememberHandoff=()=>call('rememberHandoff',e);
    e.wipeCandidate=()=>{if(e.candidate){e.candidate.username='';e.candidate.password=''}e.candidate=null};
    return e;
}
const call=(name,e,...args)=>fn(name)(e,args);
const item={token:'token',top:origin,origin,documentId:'old',main:true};
const value={origin,documentId:'old',username:'fixture',password:'new-fixture',submitted:now};
const freshMain={documentId:'new',origin,main:true,state:'gone'};
test('main POST navigation is not blocked by unrelated incomplete frame scans',()=>{
    const e=setup();call('checkSuccess',e,[freshMain],false);assert.equal(e.classified,true);
});
test('no verified new main document means no save offer',()=>{
    const e=setup();call('checkSuccess',e,[],true);assert.equal(e.classified,false);
});
test('visible login in current main document blocks save offer',()=>{
    const e=setup();call('checkSuccess',e,[{...freshMain,state:'login'}],true);assert.equal(e.classified,false);
});
test('error in same-origin frame blocks save offer',()=>{
    const e=setup();call('checkSuccess',e,[freshMain,{origin,documentId:'child',main:false,state:'error'}],true);assert.equal(e.classified,false);
});
test('removed subframe still requires complete frame scan',()=>{
    const e=setup();e.candidate.main=false;call('checkSuccess',e,[freshMain],false);assert.equal(e.classified,false);
});
test('load completion before candidate preserves recognized same-origin submission',()=>{
    const e=setup();e.candidate=null;e.successfulLoad=false;call('loadingSucceeded',e,{isErrorPage:false,errorCode:0});assert.equal(e.cleared,false);assert.equal(e.successfulLoad,true);
});
test('load error clears credential state',()=>{
    const e=setup();call('loadingSucceeded',e,{isErrorPage:true,errorCode:0});assert.equal(e.cleared,true);
});
test('a later retry replaces previous candidate',()=>{
    const e=setup();const old=e.candidate;call('receive',e,item,value);assert.equal(e.candidate.password,'new-fixture');assert.equal(old.password,'');assert.equal(e.positiveProbes,0);
});
test('duplicate or older delivery does not replace newer candidate',()=>{
    const e=setup();call('receive',e,item,value);const accepted=e.candidate;
    call('receive',e,item,{...value,password:'stale-fixture',submitted:now-1});assert.equal(e.candidate,accepted);
    call('receive',e,item,value);assert.equal(e.candidate,accepted);
});
test('foreign origin, wrong token, expired delivery and disabled capture rejected',()=>{
    for(const [deltaI,deltaV,deltaE] of [[{origin:'https://foreign.test'},{},{}],[{token:'wrong'},{},{}],[{},{submitted:now-11000},{}],[{},{},{captureEnabled:false}]]){
        const e=Object.assign(setup(),deltaE);const old=e.candidate;call('receive',e,{...item,...deltaI},{...value,...deltaV});assert.equal(e.candidate,old);
    }
});
test('late candidate from bounded same-origin handoff marks navigation as submitted',()=>{
    const e=setup();e.candidate=null;e.formNavigation=false;e.handoffMain=item;e.handoffUntil=now+10000;call('receive',e,item,value);
    assert.equal(e.formNavigation,true);assert.equal(e.candidate.password,'new-fixture');
});
test('other navigation without a candidate is not classified as successful login',()=>{
    const e=setup();e.formNavigation=false;e.candidate=null;e.handoffMain=item;e.handoffUntil=now+10000;e.successfulLoad=false;
    call('loadingSucceeded',e,{isErrorPage:false,errorCode:0});assert.equal(e.successfulLoad,true);assert.equal(e.formNavigation,false);assert.equal(e.candidate,null);
});

test('bridge delivery from retired main document is accepted within handoff window',()=>{
    const e=setup();e.candidate=null;e.documents={new:{...item,documentId:'new'}};e.handoffMain=item;e.handoffUntil=now+10000;
    call('receiveBridge',e,'token','old',origin,'fixture','new-fixture',now);
    assert.equal(e.candidate?.documentId,'old');assert.equal(e.candidate?.password,'new-fixture');
});
test('bridge rejects expired handoff, wrong scope, foreign origin and subframes',()=>{
    for(const mode of ['expired','wrong-token','foreign','subframe']){
        const e=setup();e.candidate=null;e.documents={};e.handoffMain={...item};e.handoffUntil=now+10000;
        if(mode==='expired')e.handoffUntil=now-1;
        if(mode==='subframe')e.handoffMain.main=false;
        call('receiveBridge',e,mode==='wrong-token'?'wrong':'token','old',mode==='foreign'?'https://foreign.test':origin,'fixture','new-fixture',now);
        assert.equal(e.candidate,null);
    }
});
test('new navigation replaces old handoff; redirects do not prolong its deadline',()=>{
    const e=setup();e.fullLoadStarted=false;e.documents={new:{...item,documentId:'new'}};e.handoffMain=item;e.handoffUntil=now+10000;
    call('rememberHandoff',e);assert.equal(e.handoffMain.documentId,'new');
    const deadline=e.handoffUntil;e.fullLoadStarted=true;e.documents={};
    call('rememberHandoff',e);assert.equal(e.handoffMain.documentId,'new');assert.equal(e.handoffUntil,deadline);
});
test('explicit cross-origin navigation clears candidate rather than changing its origin',()=>{
    const e=setup();call('beforeNavigation',e,{isMainFrame:true,url:'https://foreign.test',navigationType:1});
    assert.equal(e.cleared,true);assert.equal(e.candidate,null);
});
