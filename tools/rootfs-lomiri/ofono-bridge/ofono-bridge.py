#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-only
"""Show the modem of ModemManager as org.ofono on the system bus.

The indicators and the phone and message programs of Lomiri only know oFono.
build() describes all oFono objects from the state of ModemManager and
NetworkManager; apply() compares that with what is on the bus and sends the
signals. Only the parts Lomiri uses are there.
"""
import datetime
import hashlib
import json
import logging
import os
from pathlib import Path

from gi.repository import Gio, GLib

V = GLib.Variant
MODEM = '/ril_0'
MM = 'org.freedesktop.ModemManager1'
MM_ROOT = '/org/freedesktop/ModemManager1'
M_MODEM, M_3GPP = MM + '.Modem', MM + '.Modem.Modem3gpp'
M_VOICE, M_TEXT = MM + '.Modem.Voice', MM + '.Modem.Messaging'
M_SIM, M_CALL, M_SMS = MM + '.Sim', MM + '.Call', MM + '.Sms'
NM = 'org.freedesktop.NetworkManager'
NM_ROOT = '/org/freedesktop/NetworkManager'
NM_DEVICE = NM + '.Device'
PROPS = 'org.freedesktop.DBus.Properties'
OBJECTS = 'org.freedesktop.DBus.ObjectManager'

# ModemManager-enums.h
REGISTRATION = {1: 'registered', 2: 'searching', 3: 'denied', 5: 'roaming',
                6: 'registered', 7: 'roaming', 9: 'registered', 10: 'roaming'}
TECHNOLOGY = ((1 << 15, 'nr'), (1 << 14, 'lte'), (0x1e0, 'umts'), (0x10, 'edge'), (0xe, 'gsm'))
CALL_STATE = {1: 'dialing', 2: 'alerting', 3: 'incoming', 4: 'active', 5: 'held', 6: 'waiting'}
CALL_TERMINATED = 7
SMS_RECEIVED = 3
LOCKS = {2: 'pin', 4: 'puk'}
# NetworkManager.h
NM_TYPE_MODEM = 8
NM_ACTIVATED = 100
NM_PREPARE = 40

COMMON = ('GetProperties()a{sv}', 'SetProperty(sv)')
CHANGED = 'PropertyChanged(sv)'
INTERFACES = {
    'Manager': (('GetModems()a(oa{sv})',), ('ModemAdded(oa{sv})', 'ModemRemoved(o)')),
    'Modem': (COMMON, (CHANGED,)),
    'SimManager': (COMMON + ('EnterPin(ss)',), (CHANGED,)),
    'NetworkRegistration': (COMMON + ('Register()', 'GetOperators()a(oa{sv})', 'Scan()a(oa{sv})'),
                            (CHANGED,)),
    'ConnectionManager': (COMMON + ('GetContexts()a(oa{sv})', 'DeactivateAll()'),
                          (CHANGED, 'ContextAdded(oa{sv})', 'ContextRemoved(o)')),
    'ConnectionContext': (COMMON, (CHANGED,)),
    'VoiceCallManager': (COMMON + ('GetCalls()a(oa{sv})', 'Dial(ss)o', 'HangupAll()', 'SwapCalls()',
                                   'HoldAndAnswer()', 'ReleaseAndAnswer()', 'SendTones(s)'),
                         (CHANGED, 'CallAdded(oa{sv})', 'CallRemoved(o)')),
    'VoiceCall': (COMMON + ('Answer()', 'Hangup()'), (CHANGED, 'DisconnectReason(s)')),
    'MessageManager': (COMMON + ('GetMessages()a(oa{sv})', 'SendMessage(ss)o'),
                       (CHANGED, 'IncomingMessage(sa{sv})', 'ImmediateMessage(sa{sv})',
                        'MessageAdded(oa{sv})', 'MessageRemoved(o)')),
    'Message': (COMMON + ('Cancel()',), (CHANGED,)),
}
# children: the interface that announces them, on the root or on the modem
PARENTS = {'Modem': ('/', 'Manager', 'Modem'),
           'ConnectionContext': (MODEM, 'ConnectionManager', 'Context'),
           'VoiceCall': (MODEM, 'VoiceCallManager', 'Call'),
           'Message': (MODEM, 'MessageManager', 'Message')}
LISTS = {'GetModems': 'Modem', 'GetContexts': 'ConnectionContext', 'GetCalls': 'VoiceCall',
         'GetMessages': 'Message'}


def split_types(text):
    """'sa{sv}' -> ['s', 'a{sv}']"""
    types, depth, current = [], 0, ''
    for char in text:
        current += char
        depth += {'(': 1, '{': 1, ')': -1, '}': -1}.get(char, 0)
        if not depth and char != 'a':
            types.append(current)
            current = ''
    return types


def signature(text):
    """'Dial(ss)o' -> ('Dial', ['s', 's'], ['o'])"""
    name, bracket, rest = text.partition('(')
    # the first type is the tuple of the arguments
    first = split_types(bracket + rest)[0]
    return name, split_types(first[1:-1]), split_types(rest[len(first) - 1:])


def interface_info(name):
    methods, signals = INTERFACES[name]
    xml = [f'<node><interface name="org.ofono.{name}">']
    for text in methods:
        method, args, results = signature(text)
        xml += [f'<method name="{method}">', *(f'<arg type="{t}" direction="in"/>' for t in args),
                *(f'<arg type="{t}" direction="out"/>' for t in results), '</method>']
    for text in signals:
        event, args, _ = signature(text)
        xml += [f'<signal name="{event}">', *(f'<arg type="{t}"/>' for t in args), '</signal>']
    return Gio.DBusNodeInfo.new_for_xml(''.join(xml + ['</interface></node>'])).interfaces[0]


class Seen:
    """Remembers the messages Lomiri has got; they stay in the modem for Phosh."""

    def __init__(self, directory):
        self.file = Path(directory) / 'messages.json'
        self.keys = json.loads(self.file.read_text()) if self.file.exists() else None

    def first_time(self, sms):
        key = hashlib.sha256('\0'.join(
            str(sms.get(k, '')) for k in ('Number', 'Timestamp', 'Text')).encode()).hexdigest()
        if key in (self.keys or ()):
            return False
        self.keys = ((self.keys or []) + [key])[-500:]
        self.file.write_text(json.dumps(self.keys))
        return True


class Bridge:
    def __init__(self, bus, seen):
        self.bus, self.seen = bus, seen
        self.infos = {name: interface_info(name) for name in INTERFACES}
        self.shown = {}      # oFono path -> {interface: {property: Variant}}
        self.ids = {}        # oFono path -> registration ids
        self.cache = {}      # path of the other services -> {interface: {property: value}}
        self.source = {}     # oFono path -> path in ModemManager
        self.sending = {}    # oFono message path -> state
        self.counter = 0
        self.pending = 0
        for sender in (MM, NM):
            bus.signal_subscribe(sender, PROPS, 'PropertiesChanged', None, None,
                                 Gio.DBusSignalFlags.NONE, self.on_properties)
            for event in ('InterfacesAdded', 'InterfacesRemoved'):
                bus.signal_subscribe(sender, OBJECTS, event, None, None,
                                     Gio.DBusSignalFlags.NONE, self.on_objects)
        for name in (MM, NM):
            Gio.bus_watch_name_on_connection(bus, name, Gio.BusNameWatcherFlags.NONE,
                                             lambda *_: self.reload(), lambda *_: self.reload())
        self.apply({'/': {'Manager': {}}})

    # state of ModemManager and NetworkManager

    def call(self, name, path, interface, method, args=None, result=None):
        return self.bus.call_sync(name, path, interface, method, args, result,
                                  Gio.DBusCallFlags.NO_AUTO_START, 5000, None).unpack()

    def start(self, name, path, interface, method, args, done=None, failed=None):
        def finish(bus, result):
            try:
                value = bus.call_finish(result).unpack()
            except GLib.Error as error:
                logging.warning('%s failed: %s', method, error.message)
                if failed:
                    failed(error)
                return
            if done:
                done(*value)
        self.bus.call(name, path, interface, method, args, None,
                      Gio.DBusCallFlags.NO_AUTO_START, 60000, None, finish)

    def fetch(self, name, path, interface):
        """Properties of an object that no object manager lists."""
        known = self.cache.setdefault(path, {})
        if interface not in known:
            known[interface], = self.call(name, path, PROPS, 'GetAll', V('(s)', (interface,)))
        return known[interface]

    def on_properties(self, _bus, _sender, path, _interface, _signal, args):
        interface, changed, _ = args.unpack()
        if interface in self.cache.get(path, {}):
            self.cache[path][interface].update(changed)
            self.schedule()

    def on_objects(self, *_args):
        self.reload()

    def reload(self):
        self.cache.clear()
        self.schedule()

    def schedule(self):
        if not self.pending:
            self.pending = GLib.idle_add(self.refresh)

    def refresh(self):
        self.pending = 0
        try:
            self.apply(self.build())
        except GLib.Error as error:
            # an object went away between its announcement and the question
            logging.info('state changed while reading it: %s', error.message)
            self.cache.clear()
            GLib.timeout_add(500, lambda: self.schedule())
        return GLib.SOURCE_REMOVE

    def modem(self):
        """Path and interfaces of the first modem."""
        for path, interfaces in self.cache.items():
            if M_MODEM in interfaces:
                return path, interfaces
        try:
            objects, = self.call(MM, MM_ROOT, OBJECTS, 'GetManagedObjects')
        except GLib.Error:
            return None, {}
        self.cache.update(objects)
        return next(((p, i) for p, i in objects.items() if M_MODEM in i), (None, {}))

    def data_device(self):
        """Path and properties of the modem in NetworkManager."""
        for path, interfaces in self.cache.items():
            if interfaces.get(NM_DEVICE, {}).get('DeviceType') == NM_TYPE_MODEM:
                return path, interfaces[NM_DEVICE]
        try:
            paths, = self.call(NM, NM_ROOT, NM, 'GetDevices')
        except GLib.Error:
            return None, {}
        for path in paths:
            device = self.fetch(NM, path, NM_DEVICE)
            if device['DeviceType'] == NM_TYPE_MODEM:
                return path, device
        return None, {}

    # the same as oFono objects

    def build(self):
        objects = {'/': {'Manager': {}}}
        path, mm = self.modem()
        if not path:
            return objects
        modem, network = mm[M_MODEM], mm.get(M_3GPP, {})
        sim = self.fetch(MM, modem['Sim'], M_SIM) if modem['Sim'] != '/' else None
        device_path, device = self.data_device()
        self.source = {MODEM: path}

        status = REGISTRATION.get(network.get('RegistrationState'), 'unregistered')
        registered = status in ('registered', 'roaming')
        code = network.get('OperatorCode', '')
        technology = next((name for bits, name in TECHNOLOGY
                           if modem['AccessTechnologies'] & bits), '')
        state = device.get('State', 0)
        interfaces = {
            'SimManager': {'Present': V('b', sim is not None),
                           'PinRequired': V('s', LOCKS.get(modem['UnlockRequired'], 'none'))},
            'NetworkRegistration': {
                'Mode': V('s', 'auto'), 'Status': V('s', status),
                'Name': V('s', network.get('OperatorName', '')),
                'MobileCountryCode': V('s', code[:3]), 'MobileNetworkCode': V('s', code[3:]),
                'Strength': V('y', modem['SignalQuality'][0]), 'Technology': V('s', technology)},
            'ConnectionManager': {
                'Attached': V('b', registered), 'Bearer': V('s', technology if registered else 'none'),
                'Suspended': V('b', False), 'RoamingAllowed': V('b', False),
                'Powered': V('b', state >= NM_PREPARE)},
            'VoiceCallManager': {'EmergencyNumbers': V('as', ['112', '911'])},
            'MessageManager': {'ServiceCenterAddress': V('s', ''),
                               'UseDeliveryReports': V('b', False),
                               'Bearer': V('s', 'cs-preferred'), 'Alphabet': V('s', 'default')},
        }
        if sim:
            home = sim.get('OperatorIdentifier', '')
            interfaces['SimManager'].update(
                SubscriberIdentity=V('s', sim.get('Imsi', '')),
                CardIdentifier=V('s', sim.get('SimIdentifier', '')),
                ServiceProviderName=V('s', sim.get('OperatorName', '')),
                MobileCountryCode=V('s', home[:3]), MobileNetworkCode=V('s', home[3:]),
                SubscriberNumbers=V('as', modem.get('OwnNumbers', [])),
                PreferredLanguages=V('as', []), LockedPins=V('as', []),
                Retries=V('a{sy}', {LOCKS[k]: min(n, 255) for k, n in
                                    modem.get('UnlockRetries', {}).items() if k in LOCKS}))
        interfaces['Modem'] = {
            'Powered': V('b', True), 'Online': V('b', True),
            'Lockdown': V('b', False), 'Emergency': V('b', False), 'Type': V('s', 'hardware'),
            'Manufacturer': V('s', modem['Manufacturer']), 'Model': V('s', modem['Model']),
            'Revision': V('s', modem['Revision']), 'Serial': V('s', modem['EquipmentIdentifier']),
            'Features': V('as', ['net', 'sim', 'sms', 'gprs']),
            'Interfaces': V('as', [f'org.ofono.{name}' for name in interfaces])}
        objects[MODEM] = interfaces

        if device_path:
            self.source[f'{MODEM}/context1'] = device_path
            objects[f'{MODEM}/context1'] = {'ConnectionContext': {
                'Name': V('s', 'Internet'), 'Type': V('s', 'internet'), 'Protocol': V('s', 'ip'),
                'Active': V('b', state == NM_ACTIVATED), 'AccessPointName': V('s', ''),
                'Username': V('s', ''), 'Password': V('s', ''), 'Preferred': V('b', True),
                'Settings': V('a{sv}', {'Interface': V('s', device.get('IpInterface', ''))})}}
        self.add_calls(objects, path, mm)
        self.add_messages(path, mm)
        for name, message in self.sending.items():
            objects[name] = {'Message': {'State': V('s', message)}}
        return objects

    def add_calls(self, objects, modem, mm):
        for path in mm.get(M_VOICE, {}).get('Calls', []):
            call = self.fetch(MM, path, M_CALL)
            if call['State'] == CALL_TERMINATED:
                # nobody else removes them here; Phosh does it in its session
                self.start(MM, modem, M_VOICE, 'DeleteCall', V('(o)', (path,)))
                continue
            name = f'{MODEM}/voicecall{int(path.rsplit("/", 1)[1]):02d}'
            self.source[name] = path
            objects[name] = {'VoiceCall': {
                'State': V('s', CALL_STATE.get(call['State'], 'dialing')),
                'LineIdentification': V('s', call['Number'] or 'withheld'),
                'Name': V('s', ''), 'IncomingLine': V('s', ''), 'Multiparty': V('b', False),
                'Emergency': V('b', False), 'RemoteHeld': V('b', False),
                'RemoteMultiparty': V('b', False), 'Information': V('s', ''), 'Icon': V('y', 0)}}

    def add_messages(self, _modem, mm):
        paths = mm.get(M_TEXT, {}).get('Messages', [])
        fresh = self.seen.keys is None
        for path in paths:
            sms = self.fetch(MM, path, M_SMS)
            if sms['State'] != SMS_RECEIVED or not self.seen.first_time(sms) or fresh:
                continue    # incomplete, known, or from before the first start
            sent = sms['Timestamp']
            try:
                local = datetime.datetime.fromisoformat(sent).astimezone().isoformat()
            except ValueError:
                local = sent
            self.emit(MODEM, 'MessageManager', 'IncomingMessage', V('(sa{sv})', (sms['Text'], {
                'Sender': V('s', sms['Number']), 'SentTime': V('s', sent),
                'LocalSentTime': V('s', local)})))
        if fresh and self.seen.keys is None:
            self.seen.keys = []

    # our side of the bus

    def emit(self, path, interface, event, args):
        self.bus.emit_signal(None, path, f'org.ofono.{interface}', event, args)

    def apply(self, objects):
        for path in [p for p in self.shown if p not in objects]:
            old = self.shown.pop(path)
            for interface in old:
                if interface == 'VoiceCall':
                    self.emit(path, interface, 'DisconnectReason', V('(s)', ('remote',)))
                    self.emit(path, interface, 'PropertyChanged',
                              V('(sv)', ('State', V('s', 'disconnected'))))
                if interface in PARENTS:
                    root, parent, kind = PARENTS[interface]
                    self.emit(root, parent, f'{kind}Removed', V('(o)', (path,)))
            for number in self.ids.pop(path):
                self.bus.unregister_object(number)
        for path, interfaces in objects.items():
            old = self.shown.get(path)
            self.shown[path] = interfaces
            if old is None:
                self.ids[path] = [self.bus.register_object(path, self.infos[name], self.on_call,
                                                           None, None) for name in interfaces]
                for interface in interfaces:
                    if interface in PARENTS:
                        root, parent, kind = PARENTS[interface]
                        self.emit(root, parent, f'{kind}Added',
                                  V('(oa{sv})', (path, interfaces[interface])))
                continue
            for interface, properties in interfaces.items():
                for key, value in properties.items():
                    before = old.get(interface, {}).get(key)
                    if before is None or not before.equal(value):
                        self.emit(path, interface, 'PropertyChanged', V('(sv)', (key, value)))

    def on_call(self, _bus, _sender, path, interface, method, args, invocation):
        interface = interface.rsplit('.', 1)[1]
        try:
            if method == 'GetProperties':
                invocation.return_value(V('(a{sv})', (self.shown[path][interface],)))
            elif method in LISTS:
                kind = LISTS[method]
                invocation.return_value(V('(a(oa{sv}))', ([
                    (p, i[kind]) for p, i in self.shown.items() if kind in i],)))
            elif method in ('GetOperators', 'Scan'):
                invocation.return_value(V('(a(oa{sv}))', ([],)))
            elif method == 'SetProperty':
                self.set_property(path, interface, *args.unpack(), invocation)
            else:
                getattr(self, method)(path, invocation, *args.unpack())
        except (AttributeError, KeyError, StopIteration) as error:
            logging.info('%s.%s: %r', interface, method, error)
            invocation.return_dbus_error('org.ofono.Error.NotAvailable', f'{method}: not available')
        except GLib.Error as error:
            invocation.return_dbus_error('org.ofono.Error.Failed', error.message)

    def forward(self, invocation, path, interface, method, args=None):
        self.start(MM, path, interface, method, args,
                   lambda *_: invocation.return_value(None),
                   lambda e: invocation.return_dbus_error('org.ofono.Error.Failed', e.message))

    def set_property(self, path, interface, name, value, invocation):
        device, state = self.data_device()
        wanted = {('ConnectionManager', 'Powered'), ('ConnectionContext', 'Active')}
        if (interface, name) not in wanted or not device:
            invocation.return_dbus_error('org.ofono.Error.NotImplemented', f'{name} is read-only')
            return
        if value and state['State'] < NM_PREPARE:
            self.call(NM, NM_ROOT, NM, 'ActivateConnection',
                      V('(ooo)', (state['AvailableConnections'][0], device, '/')))
        elif not value and state['State'] >= NM_PREPARE:
            self.call(NM, device, NM_DEVICE, 'Disconnect')
        invocation.return_value(None)

    def active_call(self, *states):
        return next(self.source[p] for p, i in self.shown.items()
                    if 'VoiceCall' in i and i['VoiceCall']['State'].unpack() in states)

    def EnterPin(self, _path, invocation, _kind, pin):
        sim = self.modem()[1][M_MODEM]['Sim']
        self.forward(invocation, sim, M_SIM, 'SendPin', V('(s)', (pin,)))

    def Register(self, _path, invocation):
        self.forward(invocation, self.source[MODEM], M_3GPP, 'Register', V('(s)', ('',)))

    def Dial(self, _path, invocation, number, _hide):
        modem = self.source[MODEM]

        def created(call):
            name = f'{MODEM}/voicecall{int(call.rsplit("/", 1)[1]):02d}'
            invocation.return_value(V('(o)', (name,)))
            self.start(MM, call, M_CALL, 'Start', None)
        self.start(MM, modem, M_VOICE, 'CreateCall', V('(a{sv})', ({'number': V('s', number)},)),
                   created, lambda e: invocation.return_dbus_error('org.ofono.Error.Failed', e.message))

    def Answer(self, path, invocation):
        self.forward(invocation, self.source[path], M_CALL, 'Accept')

    def Hangup(self, path, invocation):
        self.forward(invocation, self.source[path], M_CALL, 'Hangup')

    def HangupAll(self, _path, invocation):
        self.forward(invocation, self.source[MODEM], M_VOICE, 'HangupAll')

    def SwapCalls(self, _path, invocation):
        self.forward(invocation, self.source[MODEM], M_VOICE, 'HoldAndAccept')

    HoldAndAnswer = SwapCalls

    def ReleaseAndAnswer(self, _path, invocation):
        self.forward(invocation, self.source[MODEM], M_VOICE, 'HangupAndAccept')

    def SendTones(self, _path, invocation, tones):
        call = self.active_call('active')
        for tone in tones:
            self.start(MM, call, M_CALL, 'SendDtmf', V('(s)', (tone,)))
        invocation.return_value(None)

    def SendMessage(self, _path, invocation, number, text):
        modem = self.source[MODEM]
        self.counter += 1
        name = f'{MODEM}/message_{self.counter}'

        def finish(sms, state):
            self.sending[name] = state
            self.refresh()
            del self.sending[name]
            self.schedule()
            self.start(MM, modem, M_TEXT, 'Delete', V('(o)', (sms,)))

        def created(sms):
            self.sending[name] = 'pending'
            self.refresh()
            invocation.return_value(V('(o)', (name,)))
            self.start(MM, sms, M_SMS, 'Send', None, lambda: finish(sms, 'sent'),
                       lambda _e: finish(sms, 'failed'))
        self.start(MM, modem, M_TEXT, 'Create',
                   V('(a{sv})', ({'number': V('s', number), 'text': V('s', text)},)), created,
                   lambda e: invocation.return_dbus_error('org.ofono.Error.Failed', e.message))


def main():
    logging.basicConfig(level=logging.INFO, format='%(message)s')
    bus = Gio.bus_get_sync(Gio.BusType.SYSTEM)
    Bridge(bus, Seen(os.environ['STATE_DIRECTORY']))
    loop = GLib.MainLoop()

    def lost(*_):
        logging.error('org.ofono is taken or not allowed')
        loop.quit()
    Gio.bus_own_name_on_connection(bus, 'org.ofono', Gio.BusNameOwnerFlags.NONE, None, lost)
    loop.run()
    raise SystemExit(1)


if __name__ == '__main__':
    main()
