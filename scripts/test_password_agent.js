// Unit tests for the actual isolated agent with a minimal DOM/event fixture.
// This does not substitute for Qt/Chromium integration or trusted-event testing.
'use strict';
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {randomUUID} = require('node:crypto');
const {test} = require('node:test');
const root = path.join(__dirname, '..', 'qml');
const load = name => JSON.parse(readFileSync(path.join(root, name), 'utf8').match(/^var source = (.+)$/m)[1]);
const source = load('PasswordAgent.js').replace('/* ORIEL_LOGIN_MODEL */', load('FathomLoginModel.js'));
const origin = 'https://fixture.test', username = 'fixture@example.invalid', password = 'fixture-only-password';

function fixture(formAttrs = {method:'post'}, userAttrs = {id:'u',autocomplete:'username'}, extra = [], withBridge=false) {
    const listeners = new Map(), deferred = [];
    let connectBridge = null;
    const bridgeCalls=[];
    let document;
    class Element {
        constructor(tag, attrs = {}, parent = null) {
            this.tagName = tag.toUpperCase(); this.attributes = attrs; this.parentElement = parent;
            this.children = []; this.textContent = ''; this.isConnected = true;
            if(parent) parent.children.push(this);
        }
        getAttribute(k) { return Object.hasOwn(this.attributes,k) ? this.attributes[k] : null; }
        hasAttribute(k) { return Object.hasOwn(this.attributes,k); }
        get id() { return this.getAttribute('id') || ''; }
        get name() { return this.getAttribute('name') || ''; }
        get title() { return this.getAttribute('title') || ''; }
        get form() { return this.parentElement?.closest('form') || null; }
        getRootNode() { return document; }
        getBoundingClientRect() { return {left:20,right:180,top:20,bottom:40,width:160,height:20}; }
        getClientRects() { return this.isConnected && !this.hasAttribute('hidden') ? [this.getBoundingClientRect()] : []; }
        matches(selectors) {
            return selectors.split(',').some(selector=>{
                const tag = selector.match(/^[a-z][a-z0-9]*/i)?.[0];
                if(tag && this.tagName!==tag.toUpperCase()) return false;
                for(const m of selector.matchAll(/\[([\w-]+)(?:(~=|=)"?([^"\]]+)"?)?\]/g)) {
                    const value=this.getAttribute(m[1]);
                    if(value===null || (m[2]==='=' && value!==m[3]) || (m[2]==='~=' && !value.split(/\s+/).includes(m[3]))) return false;
                }
                return true;
            });
        }
        closest(selector) { for(let e=this;e;e=e.parentElement) if(e.matches(selector)) return e; return null; }
        contains(other) { for(let e=other;e;e=e.parentElement) if(e===this) return true; return false; }
        querySelectorAll(selector) {
            const out=[]; const walk=e=>{for(const child of e.children) if(child.isConnected){if(child.matches(selector))out.push(child);walk(child);}}; walk(this);return out;
        }
        remove() { this.isConnected=false; for(const child of this.children) child.remove(); }
    }
    class HTMLInputElement extends Element {
        constructor(attrs,parent) { super('input',attrs,parent);this._value='';this.labels=[];this.disabled=false;this.readOnly=false; }
        get type() { return this.getAttribute('type') || 'text'; }
        get autocomplete() { return this.getAttribute('autocomplete') || ''; }
        get value() { return this._value; } set value(v) { this._value=v; }
        dispatchEvent() {} // Programmatic autofill events are not trusted inputs.
    }
    class HTMLButtonElement extends Element {
        constructor(attrs,parent) { super('button',attrs,parent);this.textContent='Sign in'; }
        get type() { return this.getAttribute('type') || 'submit'; }
        get value() { return this.getAttribute('value') || ''; }
        get formAction() { return new URL(this.getAttribute('formaction') || origin,origin).href; }
        get formMethod() { return this.getAttribute('formmethod') || 'get'; }
        get formTarget() { return this.getAttribute('formtarget') || ''; }
    }
    class HTMLFormElement extends Element {
        constructor(attrs,parent) { super('form',attrs,parent); }
        get action() { return new URL(this.getAttribute('action') || origin,origin).href; }
        get method() { return this.getAttribute('method') || 'get'; }
        get target() { return this.getAttribute('target') || ''; }
        get elements() { return this.querySelectorAll('input,button'); }
    }
    const body = new Element('body');
    const form = new HTMLFormElement(formAttrs,body);
    const u = new HTMLInputElement(userAttrs,form);
    const p = new HTMLInputElement({id:'p',type:'password',autocomplete:'current-password'},form);
    const button = new HTMLButtonElement({id:'go'},form);
    const others=extra.map(attrs=>new HTMLInputElement(attrs,form));
    document = {body,activeElement:body,visibilityState:'visible',hasFocus:()=>true,
        querySelectorAll:s=>body.querySelectorAll(s),addEventListener:(type,fn)=>listeners.set(type,fn)};
    const window={};window.top=window;
    const world={document,window,location:{protocol:'https:',origin,href:origin+'/login'},
        navigator:{userActivation:{isActive:true}},crypto:{randomUUID},URL,TextEncoder,
        Element,HTMLInputElement,HTMLFormElement,HTMLButtonElement,Event:class {},
        getComputedStyle:()=>({visibility:'visible',display:'block',opacity:'1'}),innerWidth:1000,innerHeight:1000,
        setTimeout:(fn,delay)=>{if(delay===0)deferred.push(fn);return 1;},clearTimeout:()=>{}};
    if(withBridge) {
        world.qt={webChannelTransport:{}};
        world.QWebChannel=class {
            constructor(transport,ready) {
                connectBridge=()=>ready({objects:{orielLoginCandidate:{submitFrameCandidate:(...args)=>bridgeCalls.push(args)}}});
            }
        };
    }
    vm.runInNewContext(source,world);
    const agent=world.__orielPasswordAgent;
    const plain=x=>JSON.parse(JSON.stringify(x));
    const scan=(capture=true,fill=true,monitor=false,expectedOrigin=origin,token='test-token')=>plain(agent.scan(token,expectedOrigin,capture,fill,monitor));
    const emit=(type,target,opts={})=>{
        const event={target,isTrusted:true,defaultPrevented:false,composedPath:()=>[target],...opts};
        listeners.get(type)?.(event);return event;
    };
    const type=(e,value)=>{e.value=value;document.activeElement=e;emit('input',e);};
    const enter=()=>{type(u,username);type(p,password);};
    const flush=()=>{while(deferred.length)deferred.shift()();};
    const fill=(result,overrides={})=>plain(agent.fill({token:'test-token',document_id:result.documentId,
        origin,form_key:result.login.key,username,password,automatic:true,...overrides}));
    return {agent,document,body,form,u,p,button,others,Element,scan,emit,type,enter,flush,fill,
        bridgeCalls,connectBridge:()=>connectBridge?.()};
}
function assertCandidate(result) {
    assert.equal(result.candidate?.username,username);
    assert.equal(result.candidate?.password,password);
    assert.equal(result.candidate?.origin,origin);
}
test('safe POST: capture once and detect removed login form',()=>{
    const f=fixture();assert.equal(f.scan().login.kind,'password');f.enter();f.emit('click',f.button);f.form.remove();
    const result=f.scan();assertCandidate(result);assert.equal(result.state,'gone');assert.equal(f.scan().candidate,null);
});
test('default GET SPA: capture only after cancellation, never autofill',()=>{
    const f=fixture({});assert.equal(f.scan().login,null);f.enter();f.emit('click',f.button);
    f.emit('submit',f.form,{submitter:f.button,defaultPrevented:true});f.flush();assertCandidate(f.scan());
});
test('uncancelled default GET: no candidate',()=>{
    const f=fixture({});f.scan();f.enter();f.emit('click',f.button);f.emit('submit',f.form,{submitter:f.button});f.flush();assert.equal(f.scan().candidate,null);
});
test('explicit GET and foreign POST: rejected even when cancelled',()=>{
    for(const attrs of [{method:'get'},{method:'post',action:'https://foreign.test/'}]){
        const f=fixture(attrs);assert.equal(f.scan().login,null);f.enter();f.emit('click',f.button,{defaultPrevented:true});f.emit('submit',f.form,{submitter:f.button,defaultPrevented:true});f.flush();assert.equal(f.scan().candidate,null);
    }
});
test('foreign submitter action override rejected',()=>{
    const f=fixture();f.button.attributes.formaction='https://foreign.test/';assert.equal(f.scan().login,null);f.enter();f.emit('click',f.button);f.flush();assert.equal(f.scan().candidate,null);
});
test('model disambiguates username metadata without filling secondary field',()=>{
    const f=fixture({method:'post'},{id:'login',name:'username'},[{id:'email',name:'email'}]);const r=f.scan();assert.ok(r.login);assert.equal(f.fill(r).ok,true);assert.equal(f.u.value,username);assert.equal(f.others[0].value,'');assert.equal(f.p.value,password);
});
test('duplicate explicit username fields fail closed',()=>{
    const f=fixture({method:'post'},{id:'a',autocomplete:'username'},[{id:'b',autocomplete:'username'}]);assert.equal(f.scan().login,null);
});
test('new-password field is not considered a login',()=>{
    const f=fixture();f.p.attributes.autocomplete='new-password';assert.equal(f.scan().login,null);f.enter();f.emit('click',f.button);assert.equal(f.scan().candidate,null);
});
test('synthetic input and click cannot produce candidate',()=>{
    const f=fixture();f.scan();f.u.value=username;f.p.value=password;f.emit('input',f.p,{isTrusted:false});f.emit('click',f.button,{isTrusted:false});assert.equal(f.scan().candidate,null);
});
test('wrong origin, stale token and existing password fail closed',()=>{
    const f=fixture();const r=f.scan();assert.equal(f.scan(true,true,false,'https://foreign.test'),null);assert.equal(f.fill(r,{token:'old'}).ok,false);assert.equal(f.fill(r,{origin:'https://foreign.test'}).ok,false);f.p.value='typed';assert.equal(f.fill(r).ok,false);assert.equal(f.p.value,'typed');
});
test('cookie notice outside submitted form is ignored, unknown alert is not',()=>{
    const f=fixture();f.scan();f.enter();f.emit('click',f.button);f.form.remove();const alert=new f.Element('div',{role:'alert'},f.body);alert.textContent='We use cookies';assert.equal(f.scan().state,'gone');alert.textContent='Unexpected error';assert.equal(f.scan(true,true,true).state,'error');
});
test('capture-disabled context retains no candidate',()=>{
    const f=fixture();f.scan(false);f.enter();f.emit('click',f.button);assert.equal(f.scan(false).candidate,null);
});

test('unrelated notification on a new document is not a login failure',()=>{
    const f=fixture();f.form.remove();
    const alert=new f.Element('div',{role:'alert'},f.body);alert.textContent='Your dashboard is ready';
    assert.equal(f.scan(true,true,true).state,'gone');
    alert.textContent='Incorrect username or password';
    assert.equal(f.scan(true,true,true).state,'error');
});
test('OTP challenge without autocomplete keeps login pending',()=>{
    const f=fixture({method:'post'},{id:'u',autocomplete:'username'},[{id:'app_totp',type:'text'}]);
    f.p.remove();f.u.remove();
    assert.equal(f.scan(true,true,true).state,'login');
});
test('hidden password or OTP does not block a completed document',()=>{
    const f=fixture({method:'post'},{id:'u',autocomplete:'username'},[{id:'app_totp',type:'text'}]);
    f.p.attributes['aria-hidden']='true';f.others[0].attributes.hidden='';
    assert.equal(f.scan(true,true,true).state,'gone');
});
test('late WebChannel initialization delivers an already submitted candidate with original timestamp',()=>{
    const f=fixture({method:'post'},{id:'u',autocomplete:'username'},[],true);f.scan();
    f.enter();f.emit('click',f.button);assert.equal(f.bridgeCalls.length,0);
    f.connectBridge();assert.equal(f.bridgeCalls.length,1);
    const result=f.scan();assertCandidate(result);
    assert.equal(f.bridgeCalls[0][0],'test-token');
    assert.equal(f.bridgeCalls[0][1],result.documentId);
    assert.equal(f.bridgeCalls[0][2],origin);
    assert.equal(f.bridgeCalls[0][3],username);
    assert.equal(f.bridgeCalls[0][4],password);
    assert.equal(f.bridgeCalls[0][5],result.candidate.submitted);
});
test('late WebChannel initialization cannot deliver after disarm',()=>{
    const f=fixture({method:'post'},{id:'u',autocomplete:'username'},[],true);f.scan();
    f.enter();f.emit('click',f.button);f.agent.disarm();f.connectBridge();
    assert.equal(f.bridgeCalls.length,0);
});
