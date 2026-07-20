% Stroboscopic exponential fit with user parameters defined for convenient
% characterization of mechanical resonators. Recognize autonomously the
% strobe gates and discards the data outside of these gates.

classdef MyMechStrobeFit < MyMechExponentialFit
    
    properties (GetAccess = public, SetAccess = protected)
        TdCursor  MyCursor
        SelData   MyTrace
        sel_color='r';
        cursor_auto_initialized = false;
    end
    
    methods (Access = public)
        function this = MyMechStrobeFit(varargin)
            this@MyMechExponentialFit(varargin{:})
           
            if ~isempty(this.Axes)

                %Add a horizontal cursor to set the threshold for strobe
                %gates. Position is set to 0 here; it will be
                %auto-initialized to 10% of the data range on the first
                %call to findDataSelection.
                this.TdCursor = MyCursor(this.Axes, ...
                    'orientation',  'horizontal', ...
                    'position',     0, ...
                    'Label',        'Dark threshold', ...
                    'Color',        [0.6, 0, 0]);
            end
                

        end
        
        %Include deletion of horizontal cursor when window is shut down
        
        function delete(this)
            delete@MyExponentialFit(this);
            if ~isempty(this.TdCursor)
                delete(this.TdCursor);
            end
            
            if ismethod(this.SelData, 'delete')
                %Deletes the selected data trace, such that the plot is
                %removed from the DAQ when finished
                delete(this.SelData)
            end
        end    
        
    end
    
    methods (Access = protected)
        
        function createUserParamList(this)
            createUserParamList@MyMechExponentialFit(this)
            addUserParam(this,'dark_threshold', 'title', 'Dark Threshold',...
                'editable', 'on', 'default', 0);
            addUserParam(this,'ltime_start', 'title', 'Exclusion Interval Gate On (s)',...
                'editable', 'on', 'default', 0.5);
            addUserParam(this,'ltime_end', 'title', 'Exclusion Interval Gate Off (s)',...
                'editable', 'on', 'default', 0.1);
            
            %Initiates selected data trace
            this.SelData = MyTrace( ...
                'name_x',   this.Data.name_x, ...
                'unit_x',   this.Data.unit_x, ...
                'name_y',   this.Data.name_y, ...
                'unit_y',   this.Data.unit_y);
        end
        
        % Sync the cursor line position to dark_threshold whenever
        % calcUserParams is called (i.e. after a fit or after user edits
        % the Dark Threshold field).
        function calcUserParams(this)
            calcUserParams@MyMechExponentialFit(this);
            if ~isempty(this.TdCursor)
                this.TdCursor.value = this.dark_threshold;
            end
        end

        %Re-define the data selection, including the threshold for
        %detecting strobes
                
        function ind = findDataSelection(this)
            
            if ~isempty(this.ltime_end)
                lock_time_end=this.ltime_end;
            else
                lock_time_end=0.1;
            end       
            
            if ~isempty(this.ltime_start)
                lock_time_start=this.ltime_start;
            else
                lock_time_start=0.5;
            end
            
            % Auto-initialize cursor and field to 10% of the data range on
            % the first call, so it is set from real data rather than the
            % default of 0.
            if ~this.cursor_auto_initialized
                auto_pos = min(this.Data.y) + ...
                    0.1 * (max(this.Data.y) - min(this.Data.y));
                if ~isempty(this.TdCursor)
                    this.TdCursor.value = auto_pos;
                end
                this.dark_threshold = auto_pos;
                this.cursor_auto_initialized = true;
            end

            % Cursor is authoritative: read from it and keep the field in
            % sync so the current value is always visible. The try-catch
            % guards against the GUI edit field being deleted while a data
            % listener is still firing.
            if ~isempty(this.TdCursor)
                ymin = this.TdCursor.value;
                try
                    this.dark_threshold = ymin;
                catch
                end
            else
                ymin = this.dark_threshold;
            end

            if ymin > max(this.Data.y)
                ymin = 0;
                warning(['The selected threshold is too high for the data ',...
                'range. It has been reset to 0.']);
            end
            
            ind_temp = (this.Data.y>ymin);
            ind=false(size(ind_temp));

            %Find transition times

            ind_temp=[0;diff(ind_temp)];

            %Offset transition times by lock time         
            
            strobe_on_times=this.Data.x(ind_temp==1)+lock_time_start;
            strobe_off_times=this.Data.x(ind_temp==-1)-lock_time_end;            
            
            %Handle the case in which no transitions are found
            
            if ~any(ind_temp)
                if numel(strobe_on_times)==0
                    strobe_on_times=this.Data.x(1)+lock_time_start;
                end
                if numel(strobe_off_times)==0
                    strobe_off_times=this.Data.x(end);
                end
            else
                
                %Handle strobes beginning or ending at the beginning or
                %end of the trace
                
                if numel(strobe_off_times) >=1 && numel(strobe_on_times) >=1
                    if strobe_off_times(1) < strobe_on_times(1)
                    strobe_on_times=...
                        [this.Data.x(1)+lock_time_start;strobe_on_times];
                    end
                end
                if numel(strobe_on_times) == numel(strobe_off_times)+1
                    strobe_off_times=[strobe_off_times;this.Data.x(end)];
                end
            end          

            %Construct data selection
             
            for k=1:numel(strobe_on_times)
                on_time=strobe_on_times(k);
                off_time=strobe_off_times(k);
                ind=ind | (this.Data.x<=off_time & this.Data.x >=on_time);
            end
            
            %Look for vertical cursors
            
            if this.enable_range_cursors
                xmin = min(this.RangeCursors.value);
                xmax = max(this.RangeCursors.value);
                ind = (this.Data.x>xmin & this.Data.x<xmax & ind);
            end
            
            this.SelData.x=this.Data.x(ind);
            this.SelData.y=this.Data.y(ind);
            
            if this.enable_plot && ~isempty(this.SelData);
                plotSelData(this);
            end
        end     
        
        %Plots the trace contained in the SelData MyTrace object
        function plotSelData(this, varargin)
            plot(this.SelData, this.Axes, ...
                'Color', this.sel_color, ...
                'Marker','.',...
                'LineStyle','none',...
                'make_labels', false,...
                varargin{:});
        end
       
    end
    
 
end
