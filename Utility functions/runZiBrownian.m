% Launch (or reuse) the MyZiBrownian recorder together with its GUI.
%
% Usage:
%   runZiBrownian()                       % open the GUI, then press Record
%   runZiBrownian('record_time', 30)      % preset the record time
%   runZiBrownian('record', true)         % open the GUI and start at once
%   runZiBrownian('dev_serial', 'dev1234')% override the device serial
%
% By default the instrument is created from its InstrumentList entry (the
% one you added in MyInstrumentManager), so its configured device serial
% (Address field) and other startup options are used - the same path the
% DAQ takes. If no entry named 'ZiBrownian' exists, the class is created
% directly and you must supply the correct serial via 'dev_serial'.
%
% Construction-time inputs (dev_serial/address, demod, meas_osc, signal_in,
% poll_*) apply only on first creation. Runtime settings (record_time and
% the command properties meas_osc_freq, lowpass_bw, lowpass_order,
% demod_rate) are applied on every call.
%
% Returns the MyZiBrownian instrument handle.

function Instr = runZiBrownian(varargin)

    p = inputParser();
    p.KeepUnmatched = true;

    % Name of the instrument in the Collector / InstrumentList
    addParameter(p, 'name', 'ZiBrownian', @ischar);

    % Start a recording immediately (otherwise wait for the Record button)
    addParameter(p, 'record', false, @islogical);

    parse(p, varargin{:});

    % Properties that can only be set during construction. Everything else
    % (record_time and the command properties) is applied afterwards - the
    % command properties do not yet exist while the constructor runs, so
    % they must not be forwarded to it.
    INIT_ONLY = {'dev_serial', 'address', 'demod', 'meas_osc', ...
        'signal_in', 'poll_period', 'poll_duration', 'poll_timeout'};

    unmatched = p.Unmatched;
    ctor_args = {};
    post = struct();
    for fn = fieldnames(unmatched)'
        tag = fn{1};
        if ismember(tag, INIT_ONLY)
            ctor_args = [ctor_args, {tag, unmatched.(tag)}]; %#ok<AGROW>
        else
            post.(tag) = unmatched.(tag);
        end
    end

    % Prefer the InstrumentList entry so the configured device serial is
    % honored; fall back to the explicit class if no such entry exists.
    entry_exists = false;
    try
        IL = getLocalSettings('InstrumentList');
        entry_exists = ~isempty(IL) && ...
            ismember(p.Results.name, {IL.name});
    catch
    end

    if entry_exists
        Instr = runInstrument(p.Results.name, ...
            'enable_gui', true, ctor_args{:});
    else
        Instr = runInstrument(p.Results.name, ...
            'instr_class', 'MyZiBrownian', ...
            'enable_gui',  true, ctor_args{:});
    end

    % Guard against the InstrumentList entry pointing at the wrong class
    if ~isa(Instr, 'MyZiBrownian')
        warning(['''%s'' is a %s, not MyZiBrownian. Set its Control ' ...
            'class in MyInstrumentManager to ''MyZiBrownian''.'], ...
            p.Results.name, class(Instr));
        return
    end

    % Apply/refresh runtime settings (also updates an already-running
    % instrument, for which runInstrument ignores forwarded arguments).
    for fn = fieldnames(post)'
        tag = fn{1};
        if isprop(Instr, tag)
            try
                Instr.(tag) = post.(tag);
            catch ME
                warning('Could not set %s on MyZiBrownian: %s', ...
                    tag, ME.message);
            end
        else
            warning('MyZiBrownian has no property ''%s''; ignored.', tag);
        end
    end

    if p.Results.record
        startRecording(Instr);
    end
end
